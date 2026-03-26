module Telegram
  class AiRouter
    API_URL = "https://open.bigmodel.cn/api/coding/paas/v4/chat/completions"
    MODEL = "glm-4.6"
    MAX_HISTORY = 10

    def initialize(user, chat_id)
      @user = user
      @chat_id = chat_id
      @family = user.family
    end

    def process(text)
      conversation = find_or_create_conversation
      add_message(conversation, "user", text)

      action = call_llm(conversation)
      result = dispatch(action)

      add_message(conversation, "assistant", result)
      result
    rescue => e
      Rails.logger.error("AiRouter error: #{e.class} #{e.message}")
      reply("Sorry, I had trouble understanding that. Try again or send /help for commands.")
    end

    private

    def system_prompt
      remedies = @family.remedies.order(:name).limit(50)
      members = @family.family_members.order(:name)
      low_stock = @family.remedies.low_stock(@family.low_stock_threshold_percent)

      inventory_summary = if remedies.any?
        remedies.map { |r| "- #{r.display_name}: #{r.remaining_granules}/#{r.total_granules}g (#{r.fill_percentage.to_i}%)#{' LOW' if r.low_stock?}" }.join("\n")
      else
        "(empty)"
      end

      member_list = members.any? ? members.map(&:name).join(", ") : "(none)"

      <<~SYSTEM
        You are Remedium, a homeopathy inventory management assistant. You help manage remedy stock, create prescriptions, and track inventory. You do NOT provide medical advice or remedy recommendations.

        CURRENT INVENTORY (#{remedies.count} remedies#{", #{low_stock.count} low stock" if low_stock.any?}):
        #{inventory_summary}

        FAMILY MEMBERS: #{member_list}

        Respond with ONLY a JSON object (no markdown, no explanation). Available actions:

        {"action":"show_inventory","params":{"query":"optional search term"}}
        - When user asks to see their remedies, stock, what they have

        {"action":"show_remedy","params":{"name":"Belladonna","potency":"30","scale":"CH"}}
        - When user asks about a specific remedy. Match name from inventory above. Potency/scale optional.

        {"action":"create_prescription","params":{"remedy_name":"Arnica Montana","potency":"30","scale":"CH","member":"Marco","granules_per_dose":3,"doses_per_day":3,"days":3,"confirm":false}}
        - When user wants to prescribe/take a remedy. Extract all details from their message.
        - Set confirm:true ONLY if user explicitly says "confirm" AND total granules < 50 AND they gave all parameters.
        - Otherwise set confirm:false to show summary first.
        - member is optional (null if not specified).

        {"action":"confirm_prescription","params":{}}
        - When user says "yes", "confirm", "ok" in response to a pending prescription summary.

        {"action":"show_history","params":{"limit":10}}
        - When user asks about past/recent prescriptions.

        {"action":"show_stock_alerts","params":{}}
        - When user asks what's low, running out, needs restocking.

        {"action":"show_members","params":{}}
        - When user asks about family members.

        {"action":"scan_correction","params":{"corrections":[{"index":3,"name":"Nux Vomica","potency":"200","scale":"K"}]}}
        - When user is correcting scan results. Index is 1-based line number.

        {"action":"confirm_scan","params":{}}
        - When user confirms scan results ("ok", "looks good", "confirm all", etc.)

        {"action":"reply","params":{"text":"your response"}}
        - For greetings, thanks, general chat, or questions outside your scope.
        - For medical/remedy advice questions: politely say you only manage inventory, suggest consulting their homeopath.
        - Keep responses brief and friendly.
      SYSTEM
    end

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
        parse_action(content || '{"action":"reply","params":{"text":"I didn\'t understand that."}}')
      else
        Rails.logger.error("AiRouter LLM error: #{response.status} #{response.body}")
        { "action" => "reply", "params" => { "text" => "I'm having trouble right now. Try a command like /inventory or /help." } }
      end
    rescue Faraday::TimeoutError
      { "action" => "reply", "params" => { "text" => "I'm a bit slow right now. Try /inventory or /help for quick access." } }
    end

    def build_messages(conversation)
      history = conversation.state_data["messages"] || []

      msgs = [ { role: "system", content: system_prompt } ]

      history.last(MAX_HISTORY).each do |msg|
        msgs << { role: msg["role"], content: msg["content"] }
      end

      msgs
    end

    def parse_action(text)
      cleaned = text.strip.gsub(/\A```(?:json)?\s*/, "").gsub(/\s*```\z/, "")
      JSON.parse(cleaned)
    rescue JSON::ParserError
      { "action" => "reply", "params" => { "text" => cleaned.first(500) } }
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
        reply(action.dig("params", "text") || "OK")
      else
        reply("I'm not sure what to do with that. Try sending a photo to scan remedies, or ask about your inventory.")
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

      reply("<b>Inventory</b> (#{remedies.count} remedies)\n\n#{lines.join("\n")}")
    end

    def dispatch_show_remedy(params)
      name = params&.dig("name")
      return reply("Which remedy?") unless name.present?

      scope = @family.remedies.where("name LIKE ?", "%#{name}%")
      scope = scope.where(potency: params["potency"]) if params["potency"].present?
      scope = scope.where(scale: params["scale"]) if params["scale"].present?

      remedies = scope.order(:name)
      if remedies.empty?
        return reply("No '#{name}' found in inventory.")
      end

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
      unless remedy
        return reply("'#{name}' not found in inventory. Check /inventory for available remedies.")
      end

      member = nil
      if params["member"].present?
        member = @family.family_members.where("name LIKE ?", "%#{params["member"]}%").first
      end

      gpd = (params["granules_per_dose"] || 3).to_i
      dpd = (params["doses_per_day"] || 3).to_i
      days = (params["days"] || 3).to_i
      total = gpd * dpd * days

      if remedy.remaining_granules < total
        return reply("Insufficient stock! #{remedy.display_name} has #{remedy.remaining_granules}g but #{total}g needed.")
      end

      if params["confirm"] == true && total < 50
        # Direct creation
        rx = create_prescription!(remedy, member, gpd, dpd, days)
        return reply("Prescription created!\n#{rx.remedy.display_name}#{member ? " for #{member.name}" : ""}\n#{rx.protocol_summary}\nRemaining: #{remedy.reload.remaining_granules}/#{remedy.total_granules}g")
      end

      # Store pending and ask confirmation
      conversation = find_or_create_conversation
      conversation.update_state!(
        "pending_prescription" => {
          "remedy_id" => remedy.id,
          "member_id" => member&.id,
          "granules_per_dose" => gpd,
          "doses_per_day" => dpd,
          "days" => days,
          "total" => total
        }
      )

      remaining_after = remedy.remaining_granules - total
      summary = "<b>Prescription Summary</b>\n\n"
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

      unless pending
        return reply("No pending prescription to confirm.")
      end

      remedy = @family.remedies.find(pending["remedy_id"])
      member = pending["member_id"] ? @family.family_members.find(pending["member_id"]) : nil

      rx = create_prescription!(remedy, member, pending["granules_per_dose"], pending["doses_per_day"], pending["days"])

      conversation.update_state!("pending_prescription" => nil)

      reply("Prescription created!\n#{rx.remedy.display_name}#{member ? " for #{member.name}" : ""}\n#{rx.protocol_summary}\nRemaining: #{remedy.reload.remaining_granules}/#{remedy.total_granules}g")
    end

    def dispatch_history(params)
      limit = (params&.dig("limit") || 10).to_i.clamp(1, 20)
      prescriptions = @family.prescriptions.includes(:remedy, :family_member).order(created_at: :desc).limit(limit)

      if prescriptions.empty?
        return reply("No prescriptions yet.")
      end

      lines = prescriptions.map do |rx|
        person = rx.family_member&.name || "-"
        "#{rx.created_at.strftime('%b %d')} | #{rx.remedy.display_name} for #{person} | #{rx.protocol_summary} [#{rx.status}]"
      end

      reply("<b>Recent Prescriptions</b>\n\n#{lines.join("\n")}")
    end

    def dispatch_stock_alerts
      low = @family.remedies.low_stock(@family.low_stock_threshold_percent).order(:name)

      if low.empty?
        return reply("All remedies are well stocked!")
      end

      lines = low.map { |r| "#{r.display_name}: #{r.remaining_granules}g (#{r.fill_percentage.to_i}%)" }
      reply("<b>Low Stock</b>\n\n#{lines.join("\n")}")
    end

    def dispatch_members
      members = @family.family_members.order(:name)

      if members.empty?
        return reply("No family members yet. Add them from the web app Settings.")
      end

      reply("<b>Family Members</b>\n\n#{members.map(&:name).join("\n")}")
    end

    def dispatch_scan_correction(params)
      conversation = find_or_create_conversation
      session_id = conversation.state_data["scan_session_id"]
      return reply("No active scan to correct.") unless session_id

      session = ScanSession.find_by(id: session_id)
      return reply("Scan session not found.") unless session

      items = session.scan_items.order(:id)
      corrections = params&.dig("corrections") || []

      corrections.each do |corr|
        index = corr["index"].to_i - 1
        item = items[index]
        next unless item

        updates = {}
        updates[:remedy_name] = corr["name"] if corr["name"].present?
        updates[:potency] = corr["potency"] if corr["potency"].present?
        updates[:scale] = corr["scale"] if corr["scale"].present?
        updates[:corrected] = true
        item.update!(updates)
      end

      # Show updated list
      items.reload
      lines = items.each_with_index.map do |item, i|
        "#{i + 1}. #{item.remedy_name} #{item.potency}#{item.scale}#{item.brand.present? ? " (#{item.brand})" : ""}"
      end

      reply("Updated. Current scan:\n\n#{lines.join("\n")}\n\nSay 'confirm' to add to inventory or make more corrections.")
    end

    def dispatch_confirm_scan
      conversation = find_or_create_conversation
      session_id = conversation.state_data["scan_session_id"]
      return reply("No active scan to confirm.") unless session_id

      session = ScanSession.find_by(id: session_id)
      return reply("Scan session not found.") unless session

      merger = InventoryMerger.new(@family)
      merger.merge_scan_items(session.scan_items)
      session.confirmed!
      conversation.destroy

      reply("#{session.scan_items.count} remedies added to inventory!")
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
      messages << { "role" => role, "content" => text }
      messages = messages.last(MAX_HISTORY)
      conversation.update_state!("messages" => messages)
    end

    def reply(text)
      TelegramNotifier.send_message(chat_id: @chat_id, text: text)
      text
    end
  end
end
