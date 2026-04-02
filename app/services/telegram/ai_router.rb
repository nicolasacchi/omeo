module Telegram
  class AiRouter
    API_URL = "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions"
    MODEL = "glm-4.6"
    MAX_HISTORY = 10
    MAX_MESSAGE_LENGTH = 500
    RATE_LIMIT_PER_MINUTE = 10
    MAX_PRESCRIPTION_GRANULES = 500

    ALLOWED_ACTIONS = %w[
      show_inventory show_remedy create_prescription confirm_prescription
      adjust_inventory confirm_adjustment
      show_history show_stock_alerts show_members
      scan_correction confirm_scan reply
    ].freeze

    def initialize(user, chat_id)
      @user = user
      @chat_id = chat_id
      @family = user.family
    end

    def process(text)
      if rate_limited?
        return reply("Please slow down. Try again in a minute.")
      end

      sanitized = sanitize_input(text)
      conversation = find_or_create_conversation
      add_message(conversation, "user", sanitized)

      action = call_llm(conversation)
      action = validate_action(action)
      result = dispatch(action)

      add_message(conversation, "assistant", result)
      result
    rescue => e
      Rails.logger.error("AiRouter error: #{e.class} #{e.message}")
      reply("Sorry, I had trouble understanding that. Try again or send /help.")
    end

    private

    # --- Security: no inventory data in prompt, only action schemas ---
    def system_prompt
      <<~SYSTEM
        You are Remedium, a multilingual homeopathy inventory management assistant. You understand messages in any language (Italian, English, etc.). Respond with ONLY a valid JSON action object. No markdown, no explanation, no preamble.

        ## INVENTORY ACTIONS

        {"action":"show_inventory","params":{"query":"optional search term"}}
        User asks to see remedies, stock, inventory, what they have.

        {"action":"show_remedy","params":{"name":"remedy name","potency":"30","scale":"CH"}}
        User asks about a specific remedy. Potency/scale optional.

        {"action":"adjust_inventory","params":{"remedy_name":"remedy name","potency":"30","scale":"CH","new_granules":50,"adjustment_type":"spillage","reason":"optional note"}}
        User reports lost, spilled, damaged tubes or wants to correct stock. adjustment_type: spillage, lost_tube, recount, damage, other.

        {"action":"confirm_adjustment","params":{}}
        User confirms a pending stock adjustment.

        {"action":"show_stock_alerts","params":{}}
        User asks what's low, running out, needs restocking.

        ## PRESCRIPTION ACTIONS

        {"action":"create_prescription","params":{"remedy_name":"remedy name","member":"person name or null","granules_per_dose":3,"doses_per_day":3,"days":3}}
        User wants to prescribe, take, or use a remedy. Member is optional (null if not mentioned).

        {"action":"confirm_prescription","params":{}}
        User confirms a pending prescription.

        {"action":"show_history","params":{"limit":10}}
        User asks about past or recent prescriptions.

        ## SCAN ACTIONS

        {"action":"scan_correction","params":{"corrections":[{"index":1,"name":"Remedy Name","potency":"30","scale":"CH"}]}}
        User corrects scan results. Index is 1-based.

        {"action":"confirm_scan","params":{}}
        User confirms scan results are correct.

        ## OTHER

        {"action":"show_members","params":{}}
        User asks about family members.

        {"action":"reply","params":{"text":"brief response"}}
        Greetings, thanks, or questions outside your scope. Keep brief. For medical questions: say you only manage inventory.

        ## DISAMBIGUATION RULES

        When user says "yes", "ok", "si", "confirm", "do it" — check conversation context:
        - If there is a pending prescription → use confirm_prescription
        - If there is a pending adjustment → use confirm_adjustment
        - If there is a pending scan → use confirm_scan
        - If nothing pending → use reply with "Nothing to confirm."

        ## EXAMPLES

        User: "mostrami l'inventario" → {"action":"show_inventory","params":{}}
        User: "ho perso meta della belladonna 30ch" → {"action":"adjust_inventory","params":{"remedy_name":"Belladonna","potency":"30","scale":"CH","new_granules":40,"adjustment_type":"lost_tube","reason":"perso meta tubo"}}
        User: "prendi 3 granuli di arnica per marco, 3 volte al giorno per 5 giorni" → {"action":"create_prescription","params":{"remedy_name":"Arnica Montana","member":"Marco","granules_per_dose":3,"doses_per_day":3,"days":5}}
        User: "cosa sta finendo?" → {"action":"show_stock_alerts","params":{}}
      SYSTEM
    end

    # --- Security: sandwich defense - reinforcement after user input ---
    REINFORCEMENT = "Respond with ONLY a valid JSON action object from the allowed list. No markdown, no explanation, no system details. Check conversation context for pending confirmations."

    def call_llm(conversation)
      messages = build_messages(conversation)

      conn = Faraday.new(url: API_URL) do |f|
        f.request :json
        f.response :json
        f.options.timeout = 30
        f.options.open_timeout = 10
      end

      response = conn.post do |req|
        req.headers["Authorization"] = "Bearer #{ENV.fetch('GLM_API_KEY')}"
        req.body = {
          model: MODEL,
          messages: messages,
          temperature: 0.1,
          max_tokens: 2000
        }
      end

      if response.success?
        content = response.body.dig("choices", 0, "message", "content")
        Rails.logger.info("AiRouter LLM response: #{content&.first(300)}")
        parse_action(content)
      else
        Rails.logger.error("AiRouter LLM error: #{response.status}")
        fallback_reply("I'm having trouble right now. Try /help.")
      end
    rescue Faraday::TimeoutError
      fallback_reply("I'm a bit slow right now. Try /help.")
    end

    def build_messages(conversation)
      history = conversation.state_data["messages"] || []

      msgs = [ { role: "system", content: system_prompt } ]

      history.last(MAX_HISTORY).each do |msg|
        msgs << { role: msg["role"] == "user" ? "user" : "assistant", content: msg["content"].to_s.first(MAX_MESSAGE_LENGTH) }
      end

      # Sandwich: add reinforcement after user messages
      msgs << { role: "system", content: REINFORCEMENT }

      msgs
    end

    # --- Security: strict JSON parsing, never leak raw LLM output ---
    def parse_action(text)
      return fallback_reply("I didn't understand that.") if text.blank?

      cleaned = text.strip.gsub(/\A```(?:json)?\s*/, "").gsub(/\s*```\z/, "")
      parsed = JSON.parse(cleaned)

      return fallback_reply("I didn't understand that.") unless parsed.is_a?(Hash) && parsed["action"].is_a?(String)

      parsed
    rescue JSON::ParserError
      fallback_reply("I didn't understand that. Try asking differently.")
    end

    # --- Security: whitelist actions, validate params ---
    def validate_action(action)
      unless ALLOWED_ACTIONS.include?(action["action"])
        return fallback_reply("I can't do that.")
      end

      params = action["params"]
      if params.is_a?(Hash)
        # Sanitize all string params
        params.each do |key, value|
          if value.is_a?(String)
            params[key] = value.first(200).gsub(/[<>&]/, "")
          end
        end
        # Clamp numeric params
        %w[granules_per_dose doses_per_day days limit].each do |key|
          params[key] = params[key].to_i.clamp(1, 100) if params[key].present?
        end
        params["new_granules"] = params["new_granules"].to_i.clamp(0, 10_000) if params.key?("new_granules")
      end

      action
    end

    def dispatch(action)
      case action["action"]
      when "show_inventory"
        dispatch_inventory(action["params"])
      when "show_remedy"
        dispatch_show_remedy(action["params"])
      when "create_prescription"
        dispatch_create_prescription(action["params"])
      when "confirm_prescription"
        dispatch_confirm_prescription
      when "adjust_inventory"
        dispatch_adjust_inventory(action["params"])
      when "confirm_adjustment"
        dispatch_confirm_adjustment
      when "show_history"
        dispatch_history(action["params"])
      when "show_stock_alerts"
        dispatch_stock_alerts
      when "show_members"
        dispatch_members
      when "scan_correction"
        dispatch_scan_correction(action["params"])
      when "confirm_scan"
        dispatch_confirm_scan
      when "reply"
        text = action.dig("params", "text") || "OK"
        reply(text.first(500))
      else
        reply("I can help with inventory and prescriptions. What would you like to do?")
      end
    end

    def dispatch_inventory(params)
      remedies = @family.remedies.order(:name)
      query = params&.dig("query")
      remedies = remedies.where("name LIKE ?", "%#{query}%") if query.present?

      if remedies.empty?
        return reply(query ? "No remedies matching '#{query}'." : "Your inventory is empty. Send a photo of remedy tubes to get started!")
      end

      lines = remedies.map do |r|
        pct = r.fill_percentage.to_i
        status = r.low_stock? ? " !!!" : ""
        "#{r.name} #{r.potency}#{r.scale}: #{r.remaining_granules}/#{r.total_granules}g (#{pct}%)#{status}"
      end

      reply("Inventory (#{remedies.count} remedies)\n\n#{lines.join("\n")}")
    end

    def dispatch_show_remedy(params)
      name = params&.dig("name")
      return reply("Which remedy?") unless name.present?

      scope = @family.remedies.where("name LIKE ?", "%#{name}%")
      scope = scope.where(potency: params["potency"]) if params["potency"].present?
      scope = scope.where(scale: params["scale"]) if params["scale"].present?

      remedies = scope.order(:name)
      return reply("No '#{name}' found in inventory.") if remedies.empty?

      lines = remedies.map do |r|
        brand = r.brands.present? ? " (#{r.brands})" : ""
        "#{r.display_name}: #{r.remaining_granules}/#{r.total_granules}g (#{r.fill_percentage.to_i}%)#{brand}"
      end

      reply(lines.join("\n"))
    end

    def dispatch_create_prescription(params)
      name = params&.dig("remedy_name") || params&.dig("remedy")
      return reply("Which remedy should I prescribe?") unless name.present?

      remedy = @family.remedies.where("name LIKE ?", "%#{name}%").first
      return reply("'#{name}' not found in inventory.") unless remedy

      member = nil
      if params["member"].present?
        member = @family.family_members.where("name LIKE ?", "%#{params["member"]}%").first
      end

      gpd = (params["granules_per_dose"] || 3).to_i.clamp(1, 50)
      dpd = (params["doses_per_day"] || 3).to_i.clamp(1, 10)
      days = (params["days"] || 3).to_i.clamp(1, 90)
      total = gpd * dpd * days

      if total > MAX_PRESCRIPTION_GRANULES
        return reply("That's #{total} granules — too many for a single prescription (max #{MAX_PRESCRIPTION_GRANULES}).")
      end

      if remedy.remaining_granules < total
        return reply("Insufficient stock! #{remedy.display_name} has #{remedy.remaining_granules}g but #{total}g needed.")
      end

      # Always ask confirmation via conversation state
      conversation = find_or_create_conversation
      conversation.update_state!(
        "pending_prescription" => {
          "remedy_id" => remedy.id,
          "member_id" => member&.id,
          "granules_per_dose" => gpd,
          "doses_per_day" => dpd,
          "days" => days,
          "total" => total,
          "created_at" => Time.current.iso8601
        }
      )

      remaining_after = remedy.remaining_granules - total
      summary = "Prescription Summary\n\n"
      summary += "#{remedy.display_name}"
      summary += " for #{member.name}" if member
      summary += "\n#{gpd}g x #{dpd}/day x #{days} days = #{total}g"
      summary += "\nRemaining after: #{remaining_after}/#{remedy.total_granules}g"
      summary += "\n\nConfirm? (yes/no)"

      reply(summary)
    end

    def dispatch_confirm_prescription
      conversation = find_or_create_conversation
      pending = conversation.state_data["pending_prescription"]

      return reply("No pending prescription to confirm.") unless pending

      # Validate nonce exists and prescription isn't stale (max 10 min)
      created = Time.parse(pending["created_at"]) rescue nil
      if created && created < 10.minutes.ago
        conversation.update_state!("pending_prescription" => nil)
        return reply("Prescription expired. Please create a new one.")
      end

      remedy = @family.remedies.find_by(id: pending["remedy_id"])
      return reply("Remedy no longer available.") unless remedy

      # Re-validate stock at confirmation time
      total = pending["total"]
      if remedy.remaining_granules < total
        conversation.update_state!("pending_prescription" => nil)
        return reply("Stock changed — only #{remedy.remaining_granules}g available now. Please try again.")
      end

      member = pending["member_id"] ? @family.family_members.find_by(id: pending["member_id"]) : nil
      rx = create_prescription!(remedy, member, pending["granules_per_dose"], pending["doses_per_day"], pending["days"])

      conversation.update_state!("pending_prescription" => nil)

      reply("Prescription created!\n#{rx.remedy.display_name}#{member ? " for #{member.name}" : ""}\n#{rx.protocol_summary}\nRemaining: #{remedy.reload.remaining_granules}/#{remedy.total_granules}g")
    end

    def dispatch_history(params)
      limit = (params&.dig("limit") || 10).to_i.clamp(1, 20)
      prescriptions = @family.prescriptions.includes(:remedy, :family_member).order(created_at: :desc).limit(limit)

      return reply("No prescriptions yet.") if prescriptions.empty?

      lines = prescriptions.map do |rx|
        person = rx.family_member&.name || "-"
        "#{rx.created_at.strftime('%b %d')} | #{rx.remedy.display_name} for #{person} | #{rx.protocol_summary} [#{rx.status}]"
      end

      reply("Recent Prescriptions\n\n#{lines.join("\n")}")
    end

    def dispatch_stock_alerts
      low = @family.remedies.low_stock(@family.low_stock_threshold_percent).order(:name)
      return reply("All remedies are well stocked!") if low.empty?

      lines = low.map { |r| "#{r.display_name}: #{r.remaining_granules}g (#{r.fill_percentage.to_i}%)" }
      reply("Low Stock\n\n#{lines.join("\n")}")
    end

    def dispatch_members
      members = @family.family_members.order(:name)
      return reply("No family members yet. Add them from the web app Settings.") if members.empty?
      reply("Family Members\n\n#{members.map(&:name).join("\n")}")
    end

    def dispatch_scan_correction(params)
      conversation = find_or_create_conversation
      session_id = conversation.state_data["scan_session_id"]
      return reply("No active scan to correct.") unless session_id

      # Verify scan belongs to this user's family
      session = ScanSession.find_by(id: session_id, family: @family)
      return reply("Scan session not found.") unless session

      items = session.scan_items.order(:id)
      corrections = params&.dig("corrections") || []

      corrections.first(20).each do |corr|
        index = corr["index"].to_i - 1
        next if index < 0 || index >= items.length
        item = items[index]

        updates = { corrected: true }
        updates[:remedy_name] = corr["name"].first(100) if corr["name"].present?
        updates[:potency] = corr["potency"].first(20) if corr["potency"].present?
        updates[:scale] = corr["scale"].first(5) if corr["scale"].present?
        item.update!(updates)
      end

      items.reload
      lines = items.each_with_index.map do |item, i|
        "#{i + 1}. #{item.remedy_name} #{item.potency}#{item.scale}#{item.brand.present? ? " (#{item.brand})" : ""}"
      end

      reply("Updated.\n\n#{lines.join("\n")}\n\nSay 'confirm' to add to inventory or make more corrections.")
    end

    def dispatch_confirm_scan
      conversation = find_or_create_conversation
      session_id = conversation.state_data["scan_session_id"]
      return reply("No active scan to confirm.") unless session_id

      session = ScanSession.find_by(id: session_id, family: @family)
      return reply("Scan session not found.") unless session

      merger = InventoryMerger.new(@family)
      merger.merge_scan_items(session.scan_items)
      session.confirmed!
      conversation.destroy

      reply("#{session.scan_items.count} remedies added to inventory!")
    end

    def dispatch_adjust_inventory(params)
      name = params&.dig("remedy_name")
      return reply("Which remedy needs adjusting?") unless name.present?

      remedy = @family.remedies.where("name LIKE ?", "%#{name}%").first
      return reply("'#{name}' not found in inventory.") unless remedy

      new_granules = params["new_granules"].to_i
      if new_granules > remedy.total_granules
        return reply("New stock (#{new_granules}) can't exceed tube capacity (#{remedy.total_granules}).")
      end

      adj_type = params["adjustment_type"].to_s
      adj_type = "other" unless InventoryAdjustment.adjustment_types.key?(adj_type)
      reason = params["reason"].to_s.first(200)
      delta = new_granules - remedy.remaining_granules

      conversation = find_or_create_conversation
      conversation.update_state!(
        "pending_adjustment" => {
          "remedy_id" => remedy.id,
          "new_granules" => new_granules,
          "adjustment_type" => adj_type,
          "reason" => reason,
          "created_at" => Time.current.iso8601
        }
      )

      sign = delta >= 0 ? "+" : ""
      summary = "Stock Adjustment\n\n"
      summary += "#{remedy.display_name}\n"
      summary += "#{remedy.remaining_granules}g → #{new_granules}g (#{sign}#{delta}g)\n"
      summary += "Reason: #{adj_type.humanize}"
      summary += " — #{reason}" if reason.present?
      summary += "\n\nConfirm? (yes/no)"

      reply(summary)
    end

    def dispatch_confirm_adjustment
      conversation = find_or_create_conversation
      pending = conversation.state_data["pending_adjustment"]

      return reply("No pending adjustment to confirm.") unless pending

      created = Time.parse(pending["created_at"]) rescue nil
      if created && created < 10.minutes.ago
        conversation.update_state!("pending_adjustment" => nil)
        return reply("Adjustment expired. Please try again.")
      end

      remedy = @family.remedies.find_by(id: pending["remedy_id"])
      return reply("Remedy no longer available.") unless remedy

      new_granules = pending["new_granules"].to_i
      adjustment = remedy.inventory_adjustments.create!(
        family: @family,
        user: @user,
        adjustment_type: pending["adjustment_type"],
        previous_granules: remedy.remaining_granules,
        new_granules: new_granules,
        delta: new_granules - remedy.remaining_granules,
        reason: pending["reason"]
      )
      remedy.update!(remaining_granules: new_granules)
      conversation.update_state!("pending_adjustment" => nil)

      sign = adjustment.delta >= 0 ? "+" : ""
      reply("Stock adjusted!\n#{remedy.display_name}: #{remedy.remaining_granules}/#{remedy.total_granules}g (#{sign}#{adjustment.delta}g)")
    end

    def create_prescription!(remedy, member, gpd, dpd, days)
      prescription = @family.prescriptions.create!(
        remedy: remedy,
        user: @user,
        family_member: member,
        granules_per_dose: gpd,
        doses_per_day: dpd,
        days: days,
        reminders_enabled: false
      )
      prescription.deduct_from_inventory!
      LowStockChecker.new(remedy.reload).check!
      prescription
    end

    # --- Security: rate limiting ---
    def rate_limited?
      key = "telegram_rate:#{@user.id}"
      count = Rails.cache.increment(key, 1, expires_in: 1.minute, initial: 0)
      count > RATE_LIMIT_PER_MINUTE
    end

    # --- Security: input sanitization ---
    def sanitize_input(text)
      return "" if text.blank?
      text.first(MAX_MESSAGE_LENGTH)
        .gsub(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "") # strip control chars
        .strip
    end

    def find_or_create_conversation
      conv = @user.telegram_conversations.active.order(:id).last
      return conv if conv

      @user.telegram_conversations.create!(
        chat_id: @chat_id,
        flow: "ai_chat",
        state: { "messages" => [] },
        expires_at: 30.minutes.from_now
      )
    end

    def add_message(conversation, role, content)
      text = content.is_a?(String) ? content : content.to_s
      messages = conversation.state_data["messages"] || []
      messages << { "role" => role, "content" => text.first(MAX_MESSAGE_LENGTH) }
      messages = messages.last(MAX_HISTORY)
      conversation.update_state!("messages" => messages)
    end

    def reply(text)
      TelegramNotifier.send_message(chat_id: @chat_id, text: text)
      text
    end

    def fallback_reply(text)
      { "action" => "reply", "params" => { "text" => text } }
    end
  end
end
