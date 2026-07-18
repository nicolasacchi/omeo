module Telegram
  class AiRouter
    # LLM transport + endpoint/model config lives in Telegram::LlmClient.
    MAX_HISTORY = 10
    MAX_MESSAGE_LENGTH = 500
    MAX_QUERY_LENGTH = 50
    MAX_PARAM_LEN = 200            # generic LLM string-param truncation
    MAX_POTENCY_LEN = 20          # e.g. "200", "1M", "XMK"
    MAX_SCALE_LEN = 5             # e.g. "CH", "LM"
    MAX_CORRECTION_NAME_LEN = 100 # scan-correction remedy name
    MAX_CORRECTIONS = 20          # max scan-item corrections handled per message
    RATE_LIMIT_PER_MINUTE = 10
    MAX_PRESCRIPTION_GRANULES = 500
    MAX_MEMBERS_PER_PRESCRIPTION = 4
    MAX_INVENTORY_LINES = 40       # keep the listing under Telegram's 4096-char message limit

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
      # Only user messages go into the persisted history — assistant replies
      # can contain inventory data and must not be replayed to the LLM.
      add_user_message(conversation, sanitized)

      action = call_llm(conversation)
      action = validate_action(action)
      dispatch(action)
    rescue => e
      Rails.logger.error("AiRouter error: #{e.class} #{e.message}\n#{e.backtrace&.first(6)&.join("\n")}")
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
        User reports lost, spilled, damaged tubes or wants to correct stock. adjustment_type: spillage, lost_tube, recount, damage, other. Include potency and scale when known.

        {"action":"confirm_adjustment","params":{}}
        User confirms a pending stock adjustment.

        {"action":"show_stock_alerts","params":{}}
        User asks what's low, running out, needs restocking.

        ## PRESCRIPTION ACTIONS

        {"action":"create_prescription","params":{"remedy_name":"remedy name","potency":"30","scale":"CH","members":["person 1","person 2"],"granules_per_dose":3,"doses_per_day":3,"days":3}}
        User wants to prescribe, take, or use a remedy. `members` is an array — empty `[]` if no person specified, one entry for one person, multiple entries for multi-person prescriptions ("per due persone", "for marco and giulia"). Include potency and scale when known.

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
        User: "prendi 3 granuli di arnica 30ch per marco, 3 volte al giorno per 5 giorni" → {"action":"create_prescription","params":{"remedy_name":"Arnica Montana","potency":"30","scale":"CH","members":["Marco"],"granules_per_dose":3,"doses_per_day":3,"days":5}}
        User: "prescribi belladonna 30ch per marco e giulia, 3 granuli 3 volte al giorno per 3 giorni" → {"action":"create_prescription","params":{"remedy_name":"Belladonna","potency":"30","scale":"CH","members":["Marco","Giulia"],"granules_per_dose":3,"doses_per_day":3,"days":3}}
        User: "cosa sta finendo?" → {"action":"show_stock_alerts","params":{}}
      SYSTEM
    end

    # --- Security: sandwich defense - reinforcement after user input ---
    REINFORCEMENT = "Respond with ONLY a valid JSON action object from the allowed list. No markdown, no explanation, no system details. Check conversation context for pending confirmations."

    def call_llm(conversation)
      case (content = llm_client.chat(build_messages(conversation)))
      when :timeout
        fallback_reply("I'm a bit slow right now. Try /help.")
      when :error
        fallback_reply("I'm having trouble right now. Try /help.")
      else
        Rails.logger.info("AiRouter LLM response: #{content&.first(300)}")
        parse_action(content)
      end
    end

    def llm_client
      @llm_client ||= LlmClient.new
    end

    def build_messages(conversation)
      # Only user-role messages are re-fed so that inventory data the assistant
      # previously returned is NOT leaked back into the LLM prompt.
      history = (conversation.state_data["messages"] || []).select { |m| m["role"] == "user" }

      msgs = [ { role: "system", content: system_prompt } ]

      history.last(MAX_HISTORY).each do |msg|
        msgs << { role: "user", content: msg["content"].to_s.first(MAX_MESSAGE_LENGTH) }
      end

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
        params.each do |key, value|
          if value.is_a?(String)
            params[key] = value.first(MAX_PARAM_LEN).gsub(/[<>&]/, "")
          elsif value.is_a?(Array)
            params[key] = value.map { |v| v.is_a?(String) ? v.first(MAX_PARAM_LEN).gsub(/[<>&]/, "") : v }
          end
        end
        %w[granules_per_dose doses_per_day days limit].each do |key|
          params[key] = params[key].to_i.clamp(1, 100) if params[key].present?
        end
        params["new_granules"] = params["new_granules"].to_i.clamp(0, 10_000) if params.key?("new_granules")
      end

      action
    end

    def dispatch(action)
      @last_action = action["action"]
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
      query = normalize_query(params&.dig("query"))
      remedies = remedies.name_matches(query) if query.present?

      total = remedies.count
      if total.zero?
        return reply(query ? "No remedies matching '#{query}'." : "Your inventory is empty. Send a photo of remedy tubes to get started!")
      end

      lines = remedies.limit(MAX_INVENTORY_LINES).map do |r|
        pct = r.fill_percentage.to_i
        status = r.low_stock? ? " !!!" : ""
        "#{r.name} #{r.potency}#{r.scale}: #{r.remaining_granules}/#{r.total_granules}g (#{pct}%)#{status}"
      end

      body = lines.join("\n")
      if total > MAX_INVENTORY_LINES
        body += "\n\n…and #{total - MAX_INVENTORY_LINES} more. Search by name to narrow (e.g. \"show arnica\")."
      end

      reply("Inventory (#{total} remedies)\n\n#{body}")
    end

    def dispatch_show_remedy(params)
      name = normalize_query(params&.dig("name"))
      return reply("Which remedy?") unless name.present?

      base_scope = @family.remedies.name_matches(name)
      scope = base_scope
      scope = scope.where(potency: params["potency"].to_s.first(MAX_POTENCY_LEN)) if params["potency"].present?
      scope = scope.where(scale: params["scale"].to_s.first(MAX_SCALE_LEN)) if params["scale"].present?

      remedies = scope.order(:name)
      if remedies.empty?
        if base_scope.exists?
          tip = suggest_alternative_potencies(base_scope)
          return reply("No '#{name} #{params["potency"]}#{params["scale"]}' in inventory. #{tip}".strip)
        else
          tip = suggest_for_unmatched_name(name)
          msg = "No '#{name}' found in inventory."
          msg += " #{tip}" if tip
          return reply(msg)
        end
      end

      lines = remedies.map do |r|
        brand = r.brands.present? ? " (#{r.brands})" : ""
        "#{r.display_name}: #{r.remaining_granules}/#{r.total_granules}g (#{r.fill_percentage.to_i}%)#{brand}"
      end

      reply(lines.join("\n"))
    end

    def dispatch_create_prescription(params)
      name = normalize_query(params&.dig("remedy_name") || params&.dig("remedy"))
      return reply("Which remedy should I prescribe?") unless name.present?

      resolved = resolve_remedy_for(name, params["potency"], params["scale"])
      case resolved[:kind]
      when :ambiguous   then return reply(resolved[:message])
      when :wrong_potency
        return reply("'#{name} #{params["potency"]}#{params["scale"]}' not in inventory. #{resolved[:suggestion]}")
      when :unknown_name
        msg = "'#{name}' not found in inventory."
        msg += " #{resolved[:suggestion]}" if resolved[:suggestion]
        return reply(msg)
      end
      remedy = resolved[:remedy]

      # Members: accept array `members:[]`; fall back to legacy string `member`
      raw = params["members"] || (params["member"] ? [ params["member"] ] : [])
      raw = Array(raw).compact.map(&:to_s).map(&:strip).reject(&:blank?).first(MAX_MEMBERS_PER_PRESCRIPTION)
      members = []
      unresolved = []
      raw.each do |n|
        q = sanitize_like(normalize_query(n).to_s)
        m = @family.family_members.where("LOWER(name) = ?", n.downcase).first
        m ||= @family.family_members.where("name LIKE ? ESCAPE '\\'", "#{q}%").first
        m ? members << m : unresolved << n
      end
      members.uniq!(&:id)

      if unresolved.any?
        available = @family.family_members.pluck(:name)
        avail_str = available.empty? ? "no members in family yet" : "available: #{available.join(', ')}"
        return reply("I couldn't find: #{unresolved.join(', ')}. #{avail_str}.")
      end

      gpd = (params["granules_per_dose"] || 3).to_i.clamp(1, 50)
      dpd = (params["doses_per_day"] || 3).to_i.clamp(1, 10)
      days = (params["days"] || 3).to_i.clamp(1, 90)
      per_person = gpd * dpd * days
      member_count = [ members.length, 1 ].max
      total = per_person * member_count

      if per_person > MAX_PRESCRIPTION_GRANULES
        return reply("That's #{per_person} granules per person — too many for a single prescription (max #{MAX_PRESCRIPTION_GRANULES}).")
      end

      if remedy.remaining_granules < total
        return reply("Insufficient stock! #{remedy.display_name} has #{remedy.remaining_granules}g but #{total}g needed (#{per_person}g × #{member_count}).")
      end

      conversation = find_or_create_conversation
      conversation.update_state!(
        "pending_prescription" => {
          "remedy_id" => remedy.id,
          "member_ids" => members.map(&:id),
          "granules_per_dose" => gpd,
          "doses_per_day" => dpd,
          "days" => days,
          "total" => total,
          "created_at" => Time.current.iso8601
        }
      )

      remaining_after = remedy.remaining_granules - total
      summary = "Prescription Summary\n\n"
      summary += remedy.display_name
      summary += " for #{members.map(&:name).join(', ')}" if members.any?
      if members.length > 1
        summary += "\n#{gpd}g × #{dpd}/day × #{days} days = #{per_person}g per person × #{member_count} = #{total}g total"
      else
        summary += "\n#{gpd}g x #{dpd}/day x #{days} days = #{total}g"
      end
      summary += "\nRemaining after: #{remaining_after}/#{remedy.total_granules}g"
      summary += "\n\nConfirm? (yes/no)"

      reply(summary)
    end

    def dispatch_confirm_prescription
      conversation = find_or_create_conversation
      # Claim (atomically pop) the pending payload BEFORE acting so two rapid
      # "yes" messages can't both read the same pending prescription and
      # double-create it — see TelegramConversation#claim_pending!. If a
      # downstream step fails (expired, remedy gone, insufficient stock), the
      # claim stays consumed by design: the user re-issues the request.
      pending = conversation.claim_pending!("pending_prescription")

      return reply("No pending prescription to confirm.") unless pending

      created = Time.parse(pending["created_at"].to_s) rescue nil
      if created.nil? || created < 10.minutes.ago
        return reply("Prescription expired. Please create a new one.")
      end

      remedy = @family.remedies.find_by(id: pending["remedy_id"])
      return reply("Remedy no longer available.") unless remedy

      # Backward-compat: old pending payloads may carry `member_id` (singular).
      member_ids = pending["member_ids"] || (pending["member_id"] ? [ pending["member_id"] ] : [])
      members = member_ids.map { |id| @family.family_members.find_by(id: id) }.compact
      if member_ids.any? && members.empty?
        return reply("Members no longer in family. Please create a new prescription.")
      end

      created_rx = []
      target_records = members.empty? ? [ nil ] : members
      begin
        Prescription.transaction do
          target_records.each do |m|
            rx = @family.prescriptions.build(
              remedy: remedy,
              user: @user,
              family_member: m,
              granules_per_dose: pending["granules_per_dose"],
              doses_per_day: pending["doses_per_day"],
              days: pending["days"],
              reminders_enabled: false
            )
            rx.save_and_deduct!
            created_rx << rx
          end
        end
      rescue Prescription::InsufficientStock
        return reply("Stock changed — only #{remedy.reload.remaining_granules}g available now. Please try again.")
      end

      # Single low-stock check after the whole batch (not per-Rx).
      LowStockChecker.check_after_change(remedy)

      first = created_rx.first
      summary = if created_rx.length > 1
        "Prescriptions created (#{created_rx.length}):\n#{first.remedy.display_name} for #{members.map(&:name).join(', ')}\n#{first.protocol_summary} per person\nRemaining: #{remedy.remaining_granules}/#{remedy.total_granules}g"
      else
        target = members.first
        "Prescription created!\n#{first.remedy.display_name}#{target ? " for #{target.name}" : ""}\n#{first.protocol_summary}\nRemaining: #{remedy.remaining_granules}/#{remedy.total_granules}g"
      end
      reply(summary)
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
      conversation = scan_conversation
      session_id = conversation&.state_data&.dig("scan_session_id")
      return reply("No active scan to correct.") unless session_id

      session = ScanSession.find_by(id: session_id, family: @family)
      return reply("Scan session not found.") unless session

      items = session.scan_items.order(:id)
      corrections = params&.dig("corrections") || []

      corrections.first(MAX_CORRECTIONS).each do |corr|
        index = corr["index"].to_i - 1
        next if index < 0 || index >= items.length
        item = items[index]

        updates = { corrected: true }
        updates[:remedy_name] = corr["name"].to_s.first(MAX_CORRECTION_NAME_LEN) if corr["name"].present?
        updates[:potency] = corr["potency"].to_s.first(MAX_POTENCY_LEN) if corr["potency"].present?
        updates[:scale] = corr["scale"].to_s.first(MAX_SCALE_LEN) if corr["scale"].present?
        item.update!(updates)
      end

      items.reload
      lines = items.each_with_index.map do |item, i|
        "#{i + 1}. #{item.remedy_name} #{item.potency}#{item.scale}#{item.brand.present? ? " (#{item.brand})" : ""}"
      end

      reply("Updated.\n\n#{lines.join("\n")}\n\nSay 'confirm' to add to inventory or make more corrections.")
    end

    def dispatch_confirm_scan
      conversation = scan_conversation
      session_id = conversation&.state_data&.dig("scan_session_id")
      return reply("No active scan to confirm.") unless session_id

      session = ScanSession.find_by(id: session_id, family: @family)
      return reply("Scan session not found.") unless session

      unless session.confirm_and_merge!
        conversation.destroy
        return reply("That scan was already confirmed.")
      end
      conversation.destroy

      reply("#{session.scan_items.count} remedies added to inventory!")
    end

    def dispatch_adjust_inventory(params)
      name = normalize_query(params&.dig("remedy_name"))
      return reply("Which remedy needs adjusting?") unless name.present?

      resolved = resolve_remedy_for(name, params["potency"], params["scale"])
      case resolved[:kind]
      when :ambiguous   then return reply(resolved[:message])
      when :wrong_potency
        return reply("'#{name} #{params["potency"]}#{params["scale"]}' not in inventory. #{resolved[:suggestion]}".strip)
      when :unknown_name
        msg = "'#{name}' not found in inventory."
        msg += " #{resolved[:suggestion]}" if resolved[:suggestion]
        return reply(msg)
      end
      remedy = resolved[:remedy]

      new_granules = params["new_granules"].to_i
      if new_granules > remedy.total_granules
        return reply("New stock (#{new_granules}) can't exceed tube capacity (#{remedy.total_granules}).")
      end

      adj_type = params["adjustment_type"].to_s
      adj_type = "other" unless InventoryAdjustment.adjustment_types.key?(adj_type)
      reason = params["reason"].to_s.first(MAX_PARAM_LEN)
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
      # Claim (atomically pop) the pending payload BEFORE acting — see
      # dispatch_confirm_prescription / TelegramConversation#claim_pending!.
      pending = conversation.claim_pending!("pending_adjustment")

      return reply("No pending adjustment to confirm.") unless pending

      created = Time.parse(pending["created_at"].to_s) rescue nil
      if created.nil? || created < 10.minutes.ago
        return reply("Adjustment expired. Please try again.")
      end

      remedy = @family.remedies.find_by(id: pending["remedy_id"])
      return reply("Remedy no longer available.") unless remedy

      new_granules = pending["new_granules"].to_i
      adjustment = remedy.adjust_stock!(
        new_granules: new_granules,
        adjustment_type: pending["adjustment_type"],
        user: @user,
        reason: pending["reason"]
      )
      LowStockChecker.check_after_change(remedy)

      reply("Stock adjusted!\n#{remedy.display_name}: #{remedy.remaining_granules}/#{remedy.total_granules}g (#{adjustment.signed_delta}g)")
    end

    # Structured resolution result. Returns one of:
    #   { kind: :found, remedy: <Remedy> }
    #   { kind: :ambiguous, message: "Multiple matches...\n- ..." }
    #   { kind: :wrong_potency, suggestion: "Available Belladonna: 200K." }   (name matches but potency/scale filter excludes)
    #   { kind: :unknown_name, suggestion: "Did you mean Belladonna / Arnica Montana?" }  (no name match in family; suggestion may be nil if empty inventory)
    def resolve_remedy_for(name, potency = nil, scale = nil)
      base_scope = @family.remedies.name_matches(name)
      filtered = base_scope
      filtered = filtered.where(potency: potency.to_s.first(MAX_POTENCY_LEN)) if potency.present?
      filtered = filtered.where(scale: scale.to_s.first(MAX_SCALE_LEN)) if scale.present?

      results = filtered.limit(2).to_a
      case results.length
      when 1
        { kind: :found, remedy: results.first }
      when 0
        if base_scope.exists?
          # Name matches but potency/scale filter excluded all → list available potencies
          { kind: :wrong_potency, suggestion: suggest_alternative_potencies(base_scope) }
        else
          { kind: :unknown_name, suggestion: suggest_for_unmatched_name(name) }
        end
      else
        lines = filtered.limit(5).map { |r| "- #{r.display_name}" }
        { kind: :ambiguous, message: "Multiple matches for '#{name}'. Please specify potency and scale:\n#{lines.join("\n")}" }
      end
    end

    def suggest_for_unmatched_name(name)
      return nil if @family.remedies.empty?
      candidates = @family.remedies.pluck(:name).uniq
      ranked = candidates
        .map { |c| [ c, RemedyDictionary.levenshtein(name.to_s.downcase, c.downcase) ] }
        .select { |_, d| d <= 4 }
        .sort_by { |_, d| d }
        .first(3)
        .map(&:first)
      return nil if ranked.empty?
      "Did you mean #{ranked.join(' / ')}?"
    end

    def suggest_alternative_potencies(scope)
      variants = scope.map { |r| "#{r.potency}#{r.scale}" }.uniq
      sample_name = scope.first&.name
      return nil if variants.empty? || sample_name.blank?
      "Available #{sample_name}: #{variants.join(', ')}."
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
        .gsub(/[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]/, "")
        .strip
    end

    def normalize_query(text)
      return nil if text.blank?
      text.to_s.strip.first(MAX_QUERY_LENGTH)
    end

    def sanitize_like(text)
      ActiveRecord::Base.sanitize_sql_like(text.to_s)
    end

    def find_or_create_conversation
      conv = @user.telegram_conversations.active.where(flow: "ai_chat").order(:id).last
      return conv if conv

      @user.telegram_conversations.create!(
        chat_id: @chat_id,
        flow: "ai_chat",
        state: { "messages" => [] },
        expires_at: 30.minutes.from_now
      )
    end

    # The scan-correction conversation (created on photo upload) carries the
    # scan_session_id. Kept distinct from the ai_chat conversation so chat /
    # prescription / adjustment state never co-mingles with scan state.
    def scan_conversation
      @user.telegram_conversations.active.where(flow: "scan_correction").order(:id).last
    end

    def add_user_message(conversation, content)
      text = content.is_a?(String) ? content : content.to_s
      messages = conversation.state_data["messages"] || []
      messages << { "role" => "user", "content" => text.first(MAX_MESSAGE_LENGTH) }
      messages = messages.last(MAX_HISTORY)
      conversation.update_state!("messages" => messages)
    end

    def reply(text)
      Rails.logger.info("AiRouter reply user=#{@user.id} action=#{@last_action || 'pre-dispatch'} bytes=#{text.to_s.bytesize}")
      # Every AiRouter reply is plain text (no intentional HTML tags), and it
      # interpolates DB-sourced names/brands that may contain < > & — escape the
      # whole message so HTML-mode parsing can't reject it. (Apostrophes are left
      # intact; Telegram does not support the numeric entity CGI.escapeHTML emits.)
      TelegramNotifier.send_message(chat_id: @chat_id, text: TelegramNotifier.escape_html(text))
      text
    end

    def fallback_reply(text)
      { "action" => "reply", "params" => { "text" => text } }
    end
  end
end
