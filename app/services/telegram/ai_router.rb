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
    MAX_LOCATION_LEN = 80
    MAX_REMINDER_TIMES = 10
    MAX_ADDED_GRANULES = 2000
    MAX_ADDED_TUBES = 20
    MAX_CHOICES = 20              # buttons under one question
    MAX_BUTTON_LEN = 60
    TIME_OF_DAY = /\A(?:[01]?\d|2[0-3]):[0-5]\d\z/

    # How long a proposal or question can be answered.
    PENDING_TTL = 10.minutes
    # How a user can describe a change of stock, in the order they are tried.
    AMOUNT_PARAMS = %w[amount fraction_lost fraction_remaining new_granules].freeze
    PLAN_FIELDS = %w[granules_per_dose doses_per_day days reminder_times].freeze

    ALLOWED_ACTIONS = %w[
      show_inventory show_remedy create_prescription confirm_prescription
      adjust_inventory confirm_adjustment cancel_pending
      add_tube finish_remedy set_location
      show_history show_stock_alerts show_members
      show_shopping_list add_to_shopping_list
      scan_correction confirm_scan record_dose
      show_unclear_tubes identify_tube reply
    ].freeze

    # callback_data of the buttons that answer what is kept in the conversation.
    # They name the proposal or question they were sent with, so an old button can
    # never answer a newer one; those sent before that had no id. Scan and dose
    # buttons need no conversation and belong to Telegram::Callbacks.
    PROPOSAL_BUTTON = /\A(confirm|cancel)_(prescription|adjustment)(?::(\h+))?\z/
    CHOICE_BUTTON = /\Apick:(\h+):(\d+)\z/

    # Conversation flow => the source recorded on doses logged through it. Each
    # flow keeps its own pending proposals, so a "yes" in one never confirms
    # what was proposed in the other.
    FLOW_SOURCES = { "ai_chat" => :telegram, "api_chat" => :api }.freeze

    # How the last #process went, for callers that need more than the replies:
    # the dispatched action, why nothing was understood (:rate_limited or
    # :llm_unavailable) and the exception behind a "something went wrong" reply.
    attr_reader :last_action, :failure, :error

    # `notifier` receives the replies through send_message(chat_id:, text:, reply_markup: nil),
    # as Telegram HTML.
    def initialize(user, chat_id, notifier: TelegramNotifier, flow: "ai_chat")
      @user = user
      @chat_id = chat_id
      @notifier = notifier
      @flow = flow
      @source = FLOW_SOURCES.fetch(flow)
      @family = user.family
      @locale = resolve_locale(user)
    end

    # "provider/model" that answered the last #process; nil when none did.
    def model
      llm_client.answered_by
    end

    def process(text)
      I18n.with_locale(@locale) { answer(text) }
    end

    # Handles a pressed button without the LLM: there is nothing to interpret, and
    # a stale press can't be reclassified into another action. Confirming claims
    # the proposal like a typed "yes", so a double press acts once. Returns false,
    # without a reply, for data that is not one of the buttons above.
    def dispatch_callback!(data)
      I18n.with_locale(@locale) do
        case data
        when PROPOSAL_BUTTON then answer_proposal($1, $2, $3)
        when CHOICE_BUTTON then answer_choice($1, $2)
        else next false
        end
        true
      end
    end

    private

    def answer(text)
      @failure = @error = nil
      if rate_limited?
        @failure = :rate_limited
        return reply(t("telegram.ai_router.errors.rate_limited"))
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
      @error = e
      Rails.logger.error("AiRouter error: #{e.class} #{e.message}\n#{e.backtrace&.first(6)&.join("\n")}")
      reply(t("telegram.ai_router.errors.general"))
    end

    # --- Security: no inventory data in prompt, only action schemas ---
    # NOTE: this prompt is instructions TO THE MODEL, not user-facing copy --
    # deliberately left in English/untranslated regardless of @locale.
    def system_prompt
      <<~SYSTEM
        You are Remedium, a multilingual homeopathy inventory management assistant. You understand messages in any language (Italian, English, etc.). Respond with ONLY a valid JSON action object. No markdown, no explanation, no preamble.

        ## INVENTORY ACTIONS

        {"action":"show_inventory","params":{"query":"optional search term"}}
        User asks to see remedies, stock, inventory, what they have.

        {"action":"show_remedy","params":{"name":"remedy name","potency":"30","scale":"CH"}}
        User asks about a specific remedy: how much is left, where it is kept, when it expires. Potency/scale optional.

        {"action":"adjust_inventory","params":{"remedy_name":"remedy name","potency":"30","scale":"CH","amount":-10,"adjustment_type":"spillage","reason":"optional note"}}
        User reports lost, spilled, damaged tubes, or otherwise changed stock. You do NOT know the current stock level — NEVER invent a total. Describe the CHANGE using exactly one of these params:
        - "amount": signed integer delta (negative = lost/spilled/used, positive = found), when the user gives or implies a count (e.g. "spilled 10 granules" → -10).
        - "fraction_lost": 0 to 1, the part that is GONE of what there was (e.g. "lost half", "spilled half" → 0.5, "lost all of it" → 1).
        - "fraction_remaining": 0 to 1, how full the tube IS now (e.g. "it's half full" → 0.5, "a third left" → 0.33).
        - "new_granules": ONLY when the user states an exact recount (e.g. "I counted 35 left" → 35).
        adjustment_type: spillage, lost_tube, recount, damage, other. Include potency and scale when known.

        {"action":"confirm_adjustment","params":{}}
        User confirms a pending stock adjustment, new tube or finished remedy.

        {"action":"add_tube","params":{"remedy_name":"remedy name","potency":"30","scale":"CH","tubes":1,"granules":80}}
        User bought or received new tubes of a remedy. Never use adjust_inventory for this. "tubes" defaults to 1. "granules" is the content of ONE tube: include it only when the user states it.

        {"action":"finish_remedy","params":{"remedy_name":"remedy name","potency":"30","scale":"CH"}}
        User says a remedy is finished or its tube is empty. Add "buy_again":false only when they say they won't buy it again. A question about what is finished → show_stock_alerts.

        {"action":"set_location","params":{"remedy_name":"remedy name","potency":"30","scale":"CH","location":"travel kit"}}
        User says where a remedy is kept or was put. Keep the location in the user's words. A question about where it is → show_remedy.

        {"action":"show_stock_alerts","params":{}}
        User asks what's low or running out.

        {"action":"show_shopping_list","params":{}}
        User asks for the shopping list or what to buy.

        {"action":"add_to_shopping_list","params":{"remedy_name":"remedy name","potency":"30","scale":"CH"}}
        User wants to buy a remedy later or put it on the shopping list. Already bought → add_tube.

        ## PRESCRIPTION ACTIONS

        {"action":"create_prescription","params":{"remedy_name":"remedy name","potency":"30","scale":"CH","members":["person 1","person 2"],"granules_per_dose":3,"doses_per_day":3,"days":3,"reminders":true,"reminder_times":["08:00","20:00"]}}
        User wants to prescribe, take, or use a remedy. `members` is an array — empty `[]` if no person specified, one entry for one person, multiple entries for multi-person prescriptions ("per due persone", "for marco and giulia"). Include potency and scale when known.
        Reminders: set "reminders":true only when the user asks to be reminded, and add "reminder_times" (24h "HH:MM") only when they say at what times. Omit both otherwise. If the user asks for reminders right after describing a prescription, send create_prescription again with all its details plus the reminders.

        {"action":"confirm_prescription","params":{}}
        User confirms a pending prescription.

        {"action":"show_history","params":{"limit":10}}
        User asks about past or recent prescriptions.

        {"action":"record_dose","params":{"remedy_name":"remedy name","potency":"30","scale":"CH","member":"person","status":"taken"}}
        User reports having taken or skipped a scheduled dose ("took the arnica", "ho preso l'arnica", "skip today", "ho saltato la dose di oggi"). `status` is "taken" or "skipped" — default "taken" when the user doesn't say otherwise. Include remedy_name whenever a remedy is named or clear from context; omit it only when the user gives no clue which remedy (the server will ask which one if that's ambiguous). Include potency, scale and member (who took it) only when stated.

        ## SCAN ACTIONS

        {"action":"scan_correction","params":{"corrections":[{"index":1,"name":"Remedy Name","potency":"30","scale":"CH"}]}}
        User corrects scan results or completes a tube that couldn't be read. Index is the tube's number, 1-based. Copy potency and scale exactly as the user wrote them, and send only the fields the user states; just the index if the user says that tube is right as listed.

        {"action":"confirm_scan","params":{}}
        User confirms scan results are correct.

        {"action":"show_unclear_tubes","params":{}}
        User asks which tubes are unclear or still have to be identified.

        {"action":"identify_tube","params":{"name":"remedy name","potency":"15","scale":"CH"}}
        User says what an unclear tube is, calling it by NAME (by number → scan_correction). Send only the fields the user states.

        ## OTHER

        {"action":"show_members","params":{}}
        User asks about family members.

        {"action":"cancel_pending","params":{}}
        User declines or cancels the pending prescription, adjustment, new tube or scan ("no", "annulla", "cancel", "non confermare").

        {"action":"reply","params":{"text":"brief response"}}
        Greetings, thanks, or questions outside your scope. Keep brief. For medical questions: say you only manage inventory.

        ## DISAMBIGUATION RULES

        Every turn includes a system line "Context flags: pending_prescription=<bool>, pending_adjustment=<bool>, pending_scan=<bool>" computed from server-side state — always check it before interpreting a bare "yes"/"no"-type reply.

        When user says "yes", "ok", "si", "confirm", "do it":
        - If pending_prescription=true → use confirm_prescription
        - Else if pending_adjustment=true → use confirm_adjustment
        - Else if pending_scan=true → use confirm_scan
        - Else → use reply with "Nothing to confirm."

        When user says "no", "annulla", "cancel", "non confermare":
        - If pending_prescription=true or pending_adjustment=true or pending_scan=true → use cancel_pending
        - Else → use reply

        ## EXAMPLES

        User: "mostrami l'inventario" → {"action":"show_inventory","params":{}}
        User: "ho perso meta della belladonna 30ch" → {"action":"adjust_inventory","params":{"remedy_name":"Belladonna","potency":"30","scale":"CH","fraction_lost":0.5,"adjustment_type":"other","reason":"persa metà"}}
        User: "il tubo di belladonna è pieno a metà" → {"action":"adjust_inventory","params":{"remedy_name":"Belladonna","fraction_remaining":0.5,"adjustment_type":"recount"}}
        User: "ho finito la belladonna 30" → {"action":"finish_remedy","params":{"remedy_name":"Belladonna","potency":"30"}}
        User: "prendi 3 granuli di arnica 30ch per marco, 3 volte al giorno per 5 giorni" → {"action":"create_prescription","params":{"remedy_name":"Arnica Montana","potency":"30","scale":"CH","members":["Marco"],"granules_per_dose":3,"doses_per_day":3,"days":5}}
        User: "prescribi belladonna 30ch per marco e giulia, 3 granuli 3 volte al giorno per 3 giorni" → {"action":"create_prescription","params":{"remedy_name":"Belladonna","potency":"30","scale":"CH","members":["Marco","Giulia"],"granules_per_dose":3,"doses_per_day":3,"days":3}}
        User: "arnica 30ch 3 granuli 2 volte al giorno per 5 giorni, ricordamelo alle 8 e alle 20" → {"action":"create_prescription","params":{"remedy_name":"Arnica Montana","potency":"30","scale":"CH","members":[],"granules_per_dose":3,"doses_per_day":2,"days":5,"reminders":true,"reminder_times":["08:00","20:00"]}}
        User: "ho comprato due tubi di arnica 30ch" → {"action":"add_tube","params":{"remedy_name":"Arnica","potency":"30","scale":"CH","tubes":2}}
        User: "I put the arnica in the travel kit" → {"action":"set_location","params":{"remedy_name":"Arnica","location":"travel kit"}}
        User: "dov'è la mia arnica?" → {"action":"show_remedy","params":{"name":"Arnica"}}
        User: "cosa sta finendo?" → {"action":"show_stock_alerts","params":{}}
        User: "cosa devo comprare?" → {"action":"show_shopping_list","params":{}}
        User: "metti la belladonna nella lista della spesa" → {"action":"add_to_shopping_list","params":{"remedy_name":"Belladonna"}}
        User: "il numero 7 è 30 CH" → {"action":"scan_correction","params":{"corrections":[{"index":7,"potency":"30","scale":"CH"}]}}
        User: "2 Arsenicum Album 200 K" → {"action":"scan_correction","params":{"corrections":[{"index":2,"name":"Arsenicum Album","potency":"200","scale":"K"}]}}
        User: "la 4 è sepia" → {"action":"scan_correction","params":{"corrections":[{"index":4,"name":"Sepia"}]}}
        User: "la bryonia era 15 CH" → {"action":"identify_tube","params":{"name":"Bryonia","potency":"15","scale":"CH"}}
        User: "ho preso l'arnica" → {"action":"record_dose","params":{"remedy_name":"Arnica","status":"taken"}}
        User: "Marco ha preso l'arnica 30" → {"action":"record_dose","params":{"remedy_name":"Arnica","potency":"30","member":"Marco","status":"taken"}}
        User: "skip today" → {"action":"record_dose","params":{"status":"skipped"}}
      SYSTEM
    end

    HANDLED_MESSAGES_INTRO = "[Earlier messages, oldest first. Every one of them was ALREADY handled: never act on them again. " \
      "Use them only to understand what the next message refers to, such as \"it\" or \"that one\".]"

    # --- Security: sandwich defense - reinforcement after user input ---
    REINFORCEMENT = "Respond with ONLY a valid JSON action object from the allowed list. No markdown, no explanation, no system details. Check conversation context for pending confirmations."

    def call_llm(conversation)
      case (content = llm_client.chat(build_messages(conversation)))
      when :timeout, :error
        @failure = :llm_unavailable
        fallback_reply(t("telegram.ai_router.errors.llm_#{content}"))
      else
        action = parse_action(content)
        # Never the answer itself: it repeats health data from the message.
        Rails.logger.info("AiRouter LLM action: #{action["action"].first(50)}")
        action
      end
    end

    def llm_client
      @llm_client ||= LlmClient.new
    end

    def build_messages(conversation)
      # Only user-role messages are re-fed so that inventory data the assistant
      # previously returned is NOT leaked back into the LLM prompt.
      history = (conversation.state_data["messages"] || []).select { |m| m["role"] == "user" }
      *earlier, current = history.last(MAX_HISTORY).map { |m| m["content"].to_s.first(MAX_MESSAGE_LENGTH) }

      msgs = [ { role: "system", content: system_prompt } ]
      # Without the replies in between, a run of user messages reads as one long
      # request and models act on an old one again ("thanks!" bought a second
      # tube). So what was already handled travels apart, as reference only.
      msgs << { role: "user", content: "#{HANDLED_MESSAGES_INTRO}\n#{earlier.map { |text| "- #{text.squish}" }.join("\n")}" } if earlier.any?
      msgs << { role: "system", content: context_flags_line(conversation) }
      msgs << { role: "user", content: current } if current
      msgs << { role: "system", content: REINFORCEMENT }
      msgs
    end

    # --- Security: booleans ONLY, computed server-side — no remedy names,
    # potencies, counts, or any other inventory data may cross into the prompt.
    # Lets the model correctly disambiguate a bare "yes"/"no" without us ever
    # replaying the pending payload's contents (see DISAMBIGUATION RULES).
    def context_flags_line(conversation)
      "Context flags: pending_prescription=#{pending_prescription?(conversation)}, " \
        "pending_adjustment=#{pending_adjustment?(conversation)}, pending_scan=#{pending_scan?}"
    end

    def pending_prescription?(conversation)
      conversation.state_data["pending_prescription"].present?
    end

    def pending_adjustment?(conversation)
      conversation.state_data["pending_adjustment"].present?
    end

    # Only pending_review counts as "pending" — a scan still `processing` has
    # nothing yet to confirm.
    def pending_scan?
      session = scan_session_for(scan_conversation)
      session.present? && session.pending_review?
    end

    # --- Security: strict JSON parsing, never leak raw LLM output ---
    def parse_action(text)
      return fallback_reply(t("telegram.ai_router.errors.parse_failed")) if text.blank?

      # Models sometimes wrap the object in a code fence or in prose.
      parsed = Llm::AnswerJson.parse(text[/\{.*\}/m].to_s)

      return fallback_reply(t("telegram.ai_router.errors.parse_failed")) unless parsed.is_a?(Hash) && parsed["action"].is_a?(String)

      parsed
    rescue JSON::ParserError
      fallback_reply(t("telegram.ai_router.errors.parse_failed_retry"))
    end

    # --- Security: whitelist actions, validate params ---
    def validate_action(action)
      unless ALLOWED_ACTIONS.include?(action["action"])
        return fallback_reply(t("telegram.ai_router.errors.action_not_allowed"))
      end

      params = action["params"]
      if params.is_a?(Hash)
        params.each do |key, value|
          if value.is_a?(String)
            params[key] = value.first(MAX_PARAM_LEN).gsub(/[<>&]/, "")
          elsif value.is_a?(Array)
            # Recurse one level into Array-of-Hash params (e.g.
            # scan_correction.corrections:[{index,name,potency,scale}]) so
            # nested String values get the same strip+cap as top-level
            # scalars/array-of-string params above — mirrors that sanitization.
            params[key] = value.map do |v|
              case v
              when String then v.first(MAX_PARAM_LEN).gsub(/[<>&]/, "")
              when Hash then sanitize_hash_strings(v)
              else v
              end
            end
          end
        end
        %w[granules_per_dose doses_per_day days limit].each do |key|
          params[key] = params[key].to_i.clamp(1, 100) if params[key].present?
        end
        params["new_granules"] = params["new_granules"].to_i.clamp(0, 10_000) if params.key?("new_granules")
        params["amount"] = params["amount"].to_i.clamp(-10_000, 10_000) if params.key?("amount")
        %w[fraction_lost fraction_remaining].each do |key|
          params[key] = params[key].to_f.clamp(0.0, 1.0) if params.key?(key)
        end
        params["buy_again"] = ![ false, "false" ].include?(params["buy_again"]) if params.key?("buy_again")
        params["reminder_times"] = normalize_times(params["reminder_times"]) if params.key?("reminder_times")
        params["reminders"] = [ true, "true" ].include?(params["reminders"]) if params.key?("reminders")
        # Zero or garbage means "not stated", so the server-side default applies.
        { "granules" => MAX_ADDED_GRANULES, "tubes" => MAX_ADDED_TUBES }.each do |key, max|
          next unless params.key?(key)
          value = params[key].to_i
          if value.positive?
            params[key] = [ value, max ].min
          else
            params.delete(key)
          end
        end
      end

      action
    end

    def normalize_times(values)
      Array(values).filter_map { |v| v.to_s.strip[TIME_OF_DAY]&.rjust(5, "0") }.uniq.sort.first(MAX_REMINDER_TIMES)
    end

    # One level of nested sanitization for hashes found inside array params —
    # strip < > & and length-cap every String value, leave other types as-is.
    def sanitize_hash_strings(hash)
      hash.transform_values { |v| v.is_a?(String) ? v.first(MAX_PARAM_LEN).gsub(/[<>&]/, "") : v }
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
      when "add_tube"
        dispatch_add_tube(action["params"])
      when "finish_remedy"
        dispatch_finish_remedy(action["params"])
      when "set_location"
        dispatch_set_location(action["params"])
      when "show_shopping_list"
        dispatch_shopping_list
      when "add_to_shopping_list"
        dispatch_add_to_shopping_list(action["params"])
      when "cancel_pending"
        dispatch_cancel_pending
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
      when "record_dose"
        dispatch_record_dose(action["params"])
      when "show_unclear_tubes"
        dispatch_unclear_tubes
      when "identify_tube"
        dispatch_identify_tube(action["params"])
      when "reply"
        text = action.dig("params", "text") || "OK"
        reply(text.first(500))
      else
        reply(t("telegram.ai_router.fallback_help"))
      end
    end

    def dispatch_inventory(params)
      remedies = @family.remedies.order(:name)
      query = normalize_query(params&.dig("query"))
      remedies = remedies.name_matches(query) if query.present?

      total = remedies.count
      if total.zero?
        return reply(query ? t("telegram.ai_router.inventory.no_matches", query: query) : t("telegram.ai_router.inventory.empty"))
      end

      lines = remedies.limit(MAX_INVENTORY_LINES).map do |r|
        pct = r.fill_percentage.to_i
        status = r.low_stock? ? " !!!" : ""
        "#{r.display_name}: #{stock_of(r)} (#{pct}%)#{status}"
      end

      body = lines.join("\n")
      if total > MAX_INVENTORY_LINES
        body += "\n\n#{t('telegram.ai_router.inventory.more', count: total - MAX_INVENTORY_LINES)}"
      end

      reply("#{t('telegram.ai_router.inventory.header', total: total)}\n\n#{body}")
    end

    def dispatch_show_remedy(params)
      name = normalize_query(params&.dig("name"))
      return reply(t("telegram.ai_router.remedy.which")) unless name.present?

      base_scope = @family.remedies.named(name)
      remedies = base_scope.with_dilution(params["potency"], params["scale"]).order(:name)
      if remedies.empty?
        if base_scope.exists?
          tip = suggest_alternative_potencies(base_scope)
          return reply(t("telegram.ai_router.remedy.variant_not_found", query: "#{name} #{params["potency"]}#{params["scale"]}", tip: tip).strip)
        else
          tip = suggest_for_unmatched_name(name)
          msg = t("telegram.ai_router.remedy.not_found", name: name)
          msg += " #{tip}" if tip
          return reply(msg)
        end
      end

      lines = remedies.map do |r|
        brand = r.brands.present? ? " (#{r.brands})" : ""
        [
          "#{r.display_name}: #{stock_of(r)} (#{r.fill_percentage.to_i}%)#{brand}",
          (t("telegram.ai_router.remedy.location", location: r.location) if r.location),
          expiry_line(r)
        ].compact.join("\n")
      end

      reply(lines.join("\n"))
    end

    def expiry_line(remedy)
      return unless remedy.expires_on

      date = remedy.expires_on.strftime(t("telegram.ai_router.remedy.date_format"))
      t("telegram.ai_router.remedy.#{remedy.expired? ? 'expired' : 'expires'}", date: date)
    end

    def dispatch_create_prescription(params)
      remedy = find_remedy_or_reply(params, ask: "telegram.ai_router.prescription.which_remedy")
      return unless remedy

      # Members: accept array `members:[]`; fall back to legacy string `member`
      raw = params["members"] || (params["member"] ? [ params["member"] ] : [])
      raw = Array(raw).compact.map(&:to_s).map(&:strip).reject(&:blank?).first(MAX_MEMBERS_PER_PRESCRIPTION)
      members = []
      unresolved = []
      raw.each do |n|
        m = find_member(n)
        m ? members << m : unresolved << n
      end
      members.uniq!(&:id)
      return reply_members_not_found(unresolved) if unresolved.any?

      dpd = (params["doses_per_day"] || 3).to_i.clamp(1, 10)
      propose_prescription(remedy, members, {
        "granules_per_dose" => (params["granules_per_dose"] || 3).to_i.clamp(1, 50),
        "doses_per_day" => dpd,
        "days" => (params["days"] || 3).to_i.clamp(1, 90),
        "reminder_times" => params["reminder_times"].presence ||
          (params["reminders"] ? Prescription.default_reminder_times(dpd) : [])
      })
    end

    def find_member(name)
      members = @family.family_members
      members.where("LOWER(name) = ?", name.downcase).first ||
        members.where("name LIKE ? ESCAPE '\\'", "#{sanitize_like(normalize_query(name))}%").first
    end

    def reply_members_not_found(names)
      available = @family.family_members.pluck(:name)
      avail_str = available.empty? ? t("telegram.ai_router.prescription.no_members_yet") : t("telegram.ai_router.prescription.available_members", names: available.join(", "))
      reply(t("telegram.ai_router.prescription.members_not_found", names: names.join(", "), available: avail_str))
    end

    # Keeps a proposal until it is answered, with the stock its text was written
    # for. There is only one at a time, so a typed "yes" can only mean the newest.
    # Returns the id its buttons carry.
    def propose(key, remedy, payload)
      id = SecureRandom.hex(4)
      find_or_create_conversation.update_state!({
        "pending_prescription" => nil, "pending_adjustment" => nil
      }.merge(key => payload.merge(
        "id" => id, "remedy_id" => remedy.id, "stock" => remedy.remaining_granules, "created_at" => Time.current.iso8601
      )))
      id
    end

    # Asks which record is meant, one button each; #answer_choice goes on.
    # `options` are [ label, record ] pairs.
    def ask_which(text, options, question)
      id = SecureRandom.hex(4)
      find_or_create_conversation.update_state!(
        "pending_choice" => question.merge("id" => id, "created_at" => Time.current.iso8601)
      )
      rows = options.map { |label, record| [ { text: label.truncate(MAX_BUTTON_LEN), callback_data: "pick:#{id}:#{record.id}" } ] }
      reply(text, reply_markup: { inline_keyboard: rows })
    end

    def expired?(pending)
      Time.zone.parse(pending["created_at"]) < PENDING_TTL.ago
    end

    def answer_proposal(answer, kind, id)
      @last_action = "#{answer}_#{kind}"
      key = "pending_#{kind}"
      conversation = find_or_create_conversation
      return reply_stale_button if id.nil? || conversation.state_data.dig(key, "id") != id

      if answer == "cancel"
        conversation.claim_pending!(key) ? reply(t("telegram.ai_router.cancelled")) : reply_stale_button
      elsif kind == "prescription"
        dispatch_confirm_prescription(conversation)
      else
        dispatch_confirm_adjustment(conversation)
      end
    end

    def answer_choice(id, record_id)
      conversation = find_or_create_conversation
      question = conversation.state_data["pending_choice"]
      return reply_stale_button if question.nil? || question["id"] != id || expired?(question)

      @last_action = question["action"]
      candidates = @last_action == "record_dose" ? @family.prescriptions.active : ScanItem.to_identify(@family)
      record = candidates.find_by(id: record_id)
      return reply_stale_button unless record && conversation.claim_pending!("pending_choice")

      @last_action == "record_dose" ? log_dose(record, question["status"]) : identify_tube(record, question["changes"])
    end

    def reply_stale_button
      reply(t("telegram.ai_router.stale_button"))
    end

    # `plan` has the PLAN_FIELDS; `intro` says why it is proposed again.
    def propose_prescription(remedy, members, plan, intro: nil)
      reminder_times = plan["reminder_times"]
      per_person = plan["granules_per_dose"] * plan["doses_per_day"] * plan["days"]
      member_count = [ members.length, 1 ].max
      total = per_person * member_count

      if per_person > MAX_PRESCRIPTION_GRANULES
        return reply(t("telegram.ai_router.prescription.too_many_granules", count: per_person, max: MAX_PRESCRIPTION_GRANULES))
      end

      if remedy.remaining_granules < total
        return reply(t("telegram.ai_router.prescription.insufficient_stock", remedy: remedy.display_name, remaining: remedy.remaining_granules, needed: total, per_person: per_person, count: member_count))
      end

      id = propose("pending_prescription", remedy, plan.merge("member_ids" => members.map(&:id)))

      remaining_after = remedy.remaining_granules - total
      protocol = Prescription.new(**plan.except("reminder_times"), total_deducted: per_person).protocol_summary(locale: @locale)
      summary = "#{t('telegram.ai_router.prescription.summary_title')}\n\n"
      summary += remedy.display_name
      summary += t("telegram.ai_router.for_suffix", name: members.map(&:name).join(", ")) if members.any?
      summary += "\n#{protocol}"
      summary += "\n#{t('telegram.ai_router.prescription.summary_multi', per_person: per_person, count: member_count, total: total)}" if members.length > 1
      summary += "\n#{t('telegram.ai_router.prescription.summary_remaining', remaining: remaining_after, total: remedy.total_granules)}"
      summary += "\n#{t('telegram.ai_router.prescription.summary_reminders', times: reminder_times.join(', '))}" if reminder_times.any?
      summary += "\n\n#{t('telegram.ai_router.prescription.confirm_prompt')}"

      reply([ intro, summary ].compact.join("\n\n"), reply_markup: confirm_cancel_keyboard("prescription", id))
    end

    def dispatch_confirm_prescription(conversation = find_or_create_conversation)
      # Claim (atomically pop) the pending payload BEFORE acting so two rapid
      # "yes" messages can't both read the same pending prescription and
      # double-create it — see TelegramConversation#claim_pending!. If a
      # downstream step fails (expired, remedy gone, insufficient stock), the
      # claim stays consumed by design: the user re-issues the request.
      pending = conversation.claim_pending!("pending_prescription")

      return reply(t("telegram.ai_router.prescription.none_pending")) unless pending
      return reply(t("telegram.ai_router.prescription.expired")) if expired?(pending)

      remedy = @family.remedies.find_by(id: pending["remedy_id"])
      return reply(t("telegram.ai_router.prescription.remedy_gone")) unless remedy

      members = @family.family_members.where(id: pending["member_ids"]).to_a
      return reply(t("telegram.ai_router.prescription.members_gone")) if members.size < pending["member_ids"].size

      if remedy.remaining_granules != pending["stock"]
        return propose_prescription(remedy, members, pending.slice(*PLAN_FIELDS), intro: t("telegram.ai_router.stock_changed"))
      end

      reminder_times = pending["reminder_times"].presence
      begin
        created_rx = Prescription.prescribe!(
          family: @family, user: @user, remedy: remedy, members: members,
          granules_per_dose: pending["granules_per_dose"],
          doses_per_day: pending["doses_per_day"],
          days: pending["days"],
          reminders_enabled: reminder_times.present?,
          reminder_times: reminder_times
        )
      rescue Prescription::InsufficientStock
        return reply(t("telegram.ai_router.prescription.stock_changed", remaining: remedy.reload.remaining_granules))
      end

      first = created_rx.first
      summary = if created_rx.length > 1
        t("telegram.ai_router.prescription.created_multi",
          count: created_rx.length, remedy: first.remedy.display_name, names: members.map(&:name).join(", "),
          protocol: first.protocol_summary(locale: @locale), remaining: remedy.remaining_granules, total: remedy.total_granules)
      else
        target = members.first
        for_suffix = target ? t("telegram.ai_router.for_suffix", name: target.name) : ""
        t("telegram.ai_router.prescription.created_single",
          remedy: first.remedy.display_name, for_suffix: for_suffix,
          protocol: first.protocol_summary(locale: @locale), remaining: remedy.remaining_granules, total: remedy.total_granules)
      end
      summary += "\n#{t("telegram.ai_router.prescription.reminders_scheduled", times: reminder_times.join(', '))}" if reminder_times
      reply(summary)
    end

    def dispatch_history(params)
      limit = (params&.dig("limit") || 10).to_i.clamp(1, 20)
      prescriptions = @family.prescriptions.includes(:remedy, :family_member).order(created_at: :desc).limit(limit)

      return reply(t("telegram.ai_router.history.empty")) if prescriptions.empty?

      lines = prescriptions.map do |rx|
        person = rx.family_member&.name || "-"
        t("telegram.ai_router.history.row",
          date: I18n.l(rx.created_at.to_date, format: :day), remedy: rx.remedy.display_name, person: person,
          protocol: rx.protocol_summary(locale: @locale), status: rx.status_label)
      end

      reply("#{t('telegram.ai_router.history.header')}\n\n#{lines.join("\n")}")
    end

    def dispatch_stock_alerts
      low = @family.remedies.low_stock(@family.low_stock_threshold_percent).order(:name)
      return reply(t("telegram.ai_router.stock_alerts.all_good")) if low.empty?

      lines = low.map { |r| "#{r.display_name}: #{stock_of(r)} (#{r.fill_percentage.to_i}%)" }
      reply("#{t('telegram.ai_router.stock_alerts.header')}\n\n#{lines.join("\n")}")
    end

    def dispatch_shopping_list
      remedies = @family.remedies.to_restock(@family.low_stock_threshold_percent).order(:name)
      total = remedies.count
      return reply(t("telegram.ai_router.shopping_list.empty")) if total.zero?

      body = remedies.limit(MAX_INVENTORY_LINES)
        .map { |r| "#{r.display_name}: #{stock_of(r)}" }.join("\n")
      if total > MAX_INVENTORY_LINES
        body += "\n\n#{t('telegram.ai_router.shopping_list.more', count: total - MAX_INVENTORY_LINES)}"
      end
      reply("#{t('telegram.ai_router.shopping_list.header', total: total)}\n\n#{body}")
    end

    def dispatch_add_to_shopping_list(params)
      remedy = find_remedy_or_reply(params, ask: "telegram.ai_router.remedy.which")
      return unless remedy

      remedy.update!(restock_requested_at: Time.current)
      reply(t("telegram.ai_router.shopping_list.added", remedy: remedy.display_name))
    end

    def dispatch_set_location(params)
      remedy = find_remedy_or_reply(params, ask: "telegram.ai_router.remedy.which")
      return unless remedy

      location = params["location"].to_s.squish.first(MAX_LOCATION_LEN)
      return reply(t("telegram.ai_router.location.which", remedy: remedy.display_name)) if location.blank?

      remedy.update!(location: location)
      reply(t("telegram.ai_router.location.updated", remedy: remedy.display_name, location: remedy.location))
    end

    def dispatch_members
      members = @family.family_members.order(:name)
      return reply(t("telegram.ai_router.members.empty")) if members.empty?
      reply("#{t('telegram.ai_router.members.header')}\n\n#{members.map(&:name).join("\n")}")
    end

    def dispatch_scan_correction(params)
      session = scan_session_for(scan_conversation)
      return reply(t("telegram.ai_router.scan.no_active_to_correct")) unless session
      return reply(t("telegram.ai_router.scan.still_processing")) if session.processing?

      corrections = params&.dig("corrections") || []
      rejected = []
      session.while_reviewable! do
        items = session.scan_items.order(:id).to_a
        corrections.first(MAX_CORRECTIONS).each do |corr|
          number = corr["index"].to_i
          next unless number.between?(1, items.size)

          changes = {
            "remedy_name" => corr["name"].to_s.first(MAX_CORRECTION_NAME_LEN),
            "potency" => corr["potency"].to_s.first(MAX_POTENCY_LEN),
            "scale" => corr["scale"].to_s.first(MAX_SCALE_LEN)
          }.compact_blank
          # Whoever answers has read the label, so only missing values keep it unclear.
          items[number - 1].correct!(changes.merge("unclear" => false))
        rescue ActiveRecord::RecordInvalid
          rejected << number
        end
      end

      parts = [ scan_summary(session) ]
      parts.unshift(t("telegram.ai_router.scan.correction_rejected", numbers: rejected.join(", "))) if rejected.any?
      reply(about_photo(session, parts.join("\n\n")), reply_markup: Keyboards.scan_review(session, locale: @locale))
    rescue ScanSession::NotReviewable
      reply(t("telegram.ai_router.scan.no_active_to_correct"))
    end

    # The scan after a correction, with the same numbers as the first message.
    def scan_summary(session)
      unclear, clear = session.scan_items.order(:id).each.with_index(1).partition { |item, _| item.unclear? }

      lines = clear.map { |item, number| scan_line(number, item, "#{item.potency}#{item.scale}") }
      if unclear.any?
        lines << "" if clear.any?
        lines << t("telegram.scan_results.unclear", count: unclear.size)
        lines.concat(unclear.map { |item, number| scan_line(number, item, partial_dilution(item)) })
      end

      return t("telegram.ai_router.scan.updated", lines: lines.join("\n")) if clear.any?

      t("telegram.ai_router.scan.updated_unclear", lines: lines.join("\n"))
    end

    def scan_line(number, item, dilution)
      "#{number}. #{item.remedy_name} #{dilution}#{item.brand.present? ? " (#{item.brand})" : ""}"
    end

    # "30 ?" when the scale can't be read.
    def partial_dilution(item)
      [ item.potency, item.scale ].map { |part| part.presence || "?" }.join(" ")
    end

    def about_photo(session, text)
      [ PhotoLabel.for(session), text ].compact.join("\n")
    end

    def dispatch_confirm_scan
      conversation = scan_conversation
      session = scan_session_for(conversation)
      return reply(t("telegram.ai_router.scan.no_active_to_confirm")) unless session
      # The conversation must survive: ProcessScanJob delivers the results through it.
      return reply(t("telegram.ai_router.scan.still_processing")) if session.processing?

      # Merging adds granules, so a plain "yes" must not double the stock of
      # remedies already in inventory: let the user pick with the buttons.
      if session.pending_review? && (known = session.known_items).any?
        return reply(
          about_photo(session, t("telegram.ai_router.scan.already_in_inventory", known: known.size, total: session.clear_items.size)),
          reply_markup: Keyboards.scan_review(session, locale: @locale)
        )
      end

      merged = session.confirm_and_merge!
      conversation.destroy
      return reply(t("telegram.ai_router.scan.#{session.confirmed? ? 'already_confirmed' : 'no_active_to_confirm'}")) unless merged

      text = merged.empty? ? t("telegram.callbacks.scan.nothing_added") : t("telegram.callbacks.scan.added", count: merged.size)
      left_out = session.unclear_items.size
      text += "\n#{t("telegram.callbacks.scan.left_out", count: left_out)}" if left_out.positive?
      reply(about_photo(session, text))
    end

    def dispatch_unclear_tubes
      tubes = unclear_tubes.to_a
      return reply(t("telegram.ai_router.unclear.empty")) if tubes.empty?

      lines = tubes.first(MAX_INVENTORY_LINES).map { |tube| "- #{tube_label(tube)}" }
      lines << t("telegram.ai_router.unclear.more", count: tubes.size - lines.size) if tubes.size > lines.size
      reply("#{t("telegram.ai_router.unclear.header", count: tubes.size)}\n\n#{lines.join("\n")}\n\n#{t("telegram.ai_router.unclear.hint")}")
    end

    # Completes an unclear tube called by its name, also long after its scan was
    # confirmed. Asks unless the name fits exactly one: a tube identified wrongly
    # ends up in the stock of another remedy.
    def dispatch_identify_tube(params)
      params ||= {}
      name = normalize_query(params["name"])
      changes = {
        "remedy_name" => name,
        "potency" => params["potency"].to_s.first(MAX_POTENCY_LEN),
        "scale" => params["scale"].to_s.first(MAX_SCALE_LEN)
      }.compact_blank

      tubes = unclear_tubes.to_a
      return reply(t("telegram.ai_router.unclear.empty")) if tubes.empty?

      fitting = name ? tubes_named(tubes, name) : []
      return identify_tube(fitting.first, changes) if fitting.one?

      # When none has that name, it is most likely one without a readable name.
      nameless, named = tubes.partition { |tube| !Vision::Tube.readable?(tube.remedy_name) }
      text = name && fitting.empty? ? t("telegram.ai_router.unclear.none_named", name: name) : t("telegram.ai_router.unclear.which")
      ask_which(text, (fitting.presence || nameless + named).first(MAX_CHOICES).map { |tube| [ tube_label(tube), tube ] },
        "action" => "identify_tube", "changes" => changes)
    end

    def unclear_tubes
      ScanItem.to_identify(@family).order(scan_session_id: :desc, id: :asc)
    end

    def tube_label(tube)
      brand = " (#{tube.brand})" if tube.brand.present?
      [ "#{tube.remedy_name} #{partial_dilution(tube)}#{brand}", tube.note ].compact.join(" — ")
    end

    # A name that means one remedy fits that one. Any other may also be a part of
    # the full name: a label with only "Vomica" on it, or "natrum" typed for a
    # Natrum Muriaticum.
    def tubes_named(tubes, name)
      typed = RemedyDictionary.find_match(name)
      tubes.select do |tube|
        recorded = RemedyDictionary.find_match(tube.remedy_name)
        (recorded || tube.remedy_name).casecmp?(typed || name) ||
          (!recorded && part_of_name?(tube.remedy_name, typed || name)) ||
          (!typed && part_of_name?(name, recorded || tube.remedy_name))
      end
    end

    # Every word begins a word of the name; one or two letters could begin any.
    def part_of_name?(part, name)
      words, others = [ part, name ].map { |text| text.downcase.gsub("ph", "f").scan(/\p{L}+/) }
      words.any? && words.all? { |word| word.length > 2 && others.any? { |other| other.start_with?(word) } }
    end

    def identify_tube(tube, changes)
      label = tube_label(tube)
      name = complete_name(changes["remedy_name"])
      remedy = tube.identify!(name ? changes.merge("remedy_name" => name) : changes.except("remedy_name"))
      if remedy
        reply(t("telegram.ai_router.unclear.added", remedy: remedy.display_name,
          added: granules(tube.estimated_granules), stock: stock_of(remedy)))
      else
        reply(t("telegram.ai_router.unclear.completed", tube: "#{tube.remedy_name} #{tube.potency}#{tube.scale}"),
          reply_markup: Keyboards.scan_review(tube.scan_session, locale: @locale))
      end
    rescue ActiveRecord::RecordInvalid
      reply(t("telegram.ai_router.unclear.incomplete", tube: label))
    rescue ScanItem::NotUnclear, ScanSession::NotReviewable
      reply_stale_button
    end

    # nil for a name that could be several remedies, such as "natrum". One that
    # resembles none is a remedy the dictionary lacks.
    def complete_name(name)
      return unless name

      RemedyDictionary.find_match(name) || (name if RemedyDictionary.search(name, limit: 1).empty?)
    end

    # Records a taken/skipped DoseEvent against the most relevant ACTIVE
    # prescription for the named remedy. No inventory/stock is touched here —
    # this is adherence tracking (Prescription#doses_taken/adherence_percent),
    # not the stock-deducting create_prescription/confirm_prescription flow.
    # remedy_name is optional (the model may omit it when context makes the
    # remedy obvious); when present it narrows the active-prescription search,
    # when absent every active prescription in the family is a candidate.
    def dispatch_record_dose(params)
      params ||= {}
      status = params["status"].to_s == "skipped" ? "skipped" : "taken"
      name = normalize_query(params["remedy_name"] || params["remedy"])
      member_name = normalize_query(params["member"])
      member = find_member(member_name) if member_name
      return reply_members_not_found([ member_name ]) if member_name && !member

      remedies = @family.remedies
      remedies = remedies.named(name) if name
      scope = @family.prescriptions.active.where(remedy_id: remedies.with_dilution(params["potency"], params["scale"]).ids)
      scope = scope.where(family_member: member) if member
      candidates = scope.includes(:remedy, :family_member).order(:id).to_a
      return log_dose(candidates.first, status) if candidates.one?

      if candidates.empty?
        asked = [ [ name, "#{params["potency"]}#{params["scale"]}" ].compact_blank.join(" "), member&.name ].compact_blank.join(", ")
        return reply(asked.present? ? t("telegram.ai_router.record_dose.none_named", name: asked) : t("telegram.ai_router.record_dose.none"))
      end

      courses = candidates.first(MAX_CHOICES).map do |rx|
        [ "#{rx.remedy.display_name}#{rx.family_member ? " (#{rx.family_member.name})" : ""}", rx ]
      end
      ask_which(t("telegram.ai_router.record_dose.ambiguous", lines: courses.map { |label, _| "- #{label}" }.join("\n")),
        courses, "action" => "record_dose", "status" => status)
    end

    def log_dose(prescription, status)
      reminder = prescription.log_dose!(status: status, user: @user, source: @source).reminder

      verb = status == "taken" ? t("telegram.ai_router.record_dose.logged_taken") : t("telegram.ai_router.record_dose.logged_skipped")
      person = prescription.family_member ? t("telegram.ai_router.for_suffix", name: prescription.family_member.name) : ""
      text = t("telegram.ai_router.record_dose.progress",
        verb: verb, remedy: prescription.remedy.display_name, person: person,
        taken: prescription.doses_taken, total: prescription.total_scheduled_doses, pct: prescription.adherence_percent)
      # The reminder's own buttons, to correct the outcome.
      reply(text, reply_markup: reminder && Keyboards.dose(reminder, locale: @locale))
    end

    def dispatch_adjust_inventory(params)
      remedy = find_remedy_or_reply(params, ask: "telegram.ai_router.adjustment.which_remedy")
      return unless remedy

      amount = params.slice(*AMOUNT_PARAMS)
      return reply(t("telegram.ai_router.adjustment.need_amount")) if amount.empty?

      type = params["adjustment_type"].to_s
      propose_stock_change(remedy, amount.merge(
        "kind" => "adjust",
        "adjustment_type" => InventoryAdjustment::MANUAL_TYPES.include?(type) ? type : "other",
        "reason" => params["reason"].to_s.first(MAX_PARAM_LEN)
      ))
    end

    # A newly bought tube.
    def dispatch_add_tube(params)
      remedy = find_remedy_or_reply(params,
        ask: "telegram.ai_router.remedy.which",
        missing_hint: "telegram.ai_router.add_tube.unknown_hint")
      return unless remedy

      tubes = params["tubes"] || 1
      tube_size = params["granules"] || BrandDefault.estimate_granules(remedy.brands_list.first)
      propose_stock_change(remedy, {
        "kind" => "tube", "tubes" => tubes, "tube_size" => tube_size, "granules" => [ tube_size * tubes, MAX_ADDED_GRANULES ].min
      })
    end

    def dispatch_finish_remedy(params)
      remedy = find_remedy_or_reply(params, ask: "telegram.ai_router.remedy.which")
      return unless remedy

      propose_stock_change(remedy, { "kind" => "finish", "buy_again" => params["buy_again"] != false })
    end

    # All stock changes share the pending_adjustment slot and its buttons. `change`
    # is what the user said, so that it can be proposed again for another stock.
    def propose_stock_change(remedy, change, intro: nil)
      stock = remedy.remaining_granules
      summary =
        case change["kind"]
        when "tube"
          t("telegram.ai_router.add_tube.summary", remedy: remedy.display_name, tubes: change["tubes"],
            granules: change["granules"], before: stock, after: stock + change["granules"])
        when "finish"
          return reply_running_course(remedy) if remedy.active_prescriptions.exists?
          if stock.zero? && (change["buy_again"] || remedy.total_granules.zero?)
            return reply(t("telegram.ai_router.finish.already", remedy: remedy.display_name))
          end
          t("telegram.ai_router.finish.#{change["buy_again"] ? "summary_buy_again" : "summary_for_good"}",
            remedy: remedy.display_name, before: stock)
        else
          new_granules = compute_new_granules(remedy, change)
          return reply_running_course(remedy) if new_granules.negative?
          if new_granules > remedy.total_granules
            return reply(t("telegram.ai_router.adjustment.exceeds_capacity", new: new_granules, capacity: remedy.total_granules))
          end
          change = change.merge("new_granules" => new_granules)
          adjustment_summary(remedy, change)
        end

      id = propose("pending_adjustment", remedy, change)
      reply([ intro, summary, t("telegram.ai_router.adjustment.confirm_prompt") ].compact.join("\n\n"),
        reply_markup: confirm_cancel_keyboard("adjustment", id))
    end

    def adjustment_summary(remedy, change)
      delta = change["new_granules"] - remedy.remaining_granules
      type = InventoryAdjustment.new(adjustment_type: change["adjustment_type"]).type_label
      note = t("telegram.ai_router.adjustment.summary_reason", note: change["reason"]) if change["reason"].present?

      "#{t("telegram.ai_router.adjustment.summary_title")}\n\n#{remedy.display_name}\n" \
        "#{t("telegram.ai_router.adjustment.summary_change",
          before: remedy.remaining_granules, after: change["new_granules"], delta: format("%+d", delta))}\n" \
        "#{t("telegram.ai_router.adjustment.reason_label")} #{type}#{note}"
    end

    # The model never sees current stock, so it can only describe a CHANGE —
    # never the resulting total. Resolve that change into the absolute value
    # here: a signed delta, a part of what is in the tube, how full the tube is,
    # or (only for an explicit recount) the literal new_granules value as-is. The
    # tube also holds what is booked for running courses, and that stays theirs:
    # negative when less than that is left.
    def compute_new_granules(remedy, change)
      stock = remedy.remaining_granules
      if change.key?("amount")
        (stock + change["amount"]).clamp(0, remedy.total_granules)
      elsif change.key?("fraction_lost")
        stock - ((stock + remedy.booked_granules) * [ change["fraction_lost"], 1 ].min).round
      elsif change.key?("fraction_remaining")
        remedy.stock_at_fraction(change["fraction_remaining"])
      else
        change["new_granules"]
      end
    end

    def dispatch_cancel_pending
      conversation = find_or_create_conversation
      if pending_prescription?(conversation) || pending_adjustment?(conversation)
        # Clear BOTH pending kinds — the model isn't required to know which one
        # is active, and a stale "yes" after this must find nothing to confirm.
        conversation.claim_pending!("pending_prescription")
        conversation.claim_pending!("pending_adjustment")
        return reply(t("telegram.ai_router.cancelled"))
      end

      scan = cancel_pending_scan!
      reply(scan ? about_photo(scan, t("telegram.ai_router.scan.cancelled")) : t("telegram.ai_router.cancelled"))
    end

    # CAS on status, so a scan being confirmed at the same moment (button, web)
    # can't end up merged AND cancelled. Returns the cancelled scan, if any.
    def cancel_pending_scan!
      conversation = scan_conversation
      session = scan_session_for(conversation)
      return unless session

      cancelled = @family.scan_sessions.pending_review.where(id: session.id)
        .update_all(status: ScanSession.statuses[:cancelled], updated_at: Time.current) == 1
      return unless cancelled

      conversation.destroy
      session
    end

    def dispatch_confirm_adjustment(conversation = find_or_create_conversation)
      # Claim (atomically pop) the pending payload BEFORE acting — see
      # dispatch_confirm_prescription / TelegramConversation#claim_pending!.
      pending = conversation.claim_pending!("pending_adjustment")

      return reply(t("telegram.ai_router.adjustment.none_pending")) unless pending
      return reply(t("telegram.ai_router.adjustment.expired")) if expired?(pending)

      remedy = @family.remedies.find_by(id: pending["remedy_id"])
      return reply(t("telegram.ai_router.adjustment.remedy_gone")) unless remedy

      # Compared under the lock: writing an amount worked out for another stock
      # would undo the change in between.
      adjustment = remedy.with_lock { change_stock!(remedy, pending) if remedy.remaining_granules == pending["stock"] }
      return propose_stock_change(remedy, pending, intro: t("telegram.ai_router.stock_changed")) unless adjustment

      bought = pending["kind"] == "tube"
      # Nobody needs a "low stock" message about the tube they have just bought.
      LowStockChecker.check_after_change(remedy) unless bought && remedy.low_stock?

      key =
        if bought then "add_tube.added"
        elsif pending["kind"] == "finish" then pending["buy_again"] ? "finish.done_buy_again" : "finish.done_for_good"
        else "adjustment.adjusted"
        end
      reply(t("telegram.ai_router.#{key}",
        remedy: remedy.display_name, remaining: remedy.remaining_granules, total: remedy.total_granules, delta: adjustment.signed_delta))
    rescue Remedy::RunningCourse
      reply_running_course(remedy)
    end

    def reply_running_course(remedy)
      reply(t("telegram.ai_router.finish.running_course", remedy: remedy.display_name))
    end

    # Returns the audit row.
    def change_stock!(remedy, change)
      case change["kind"]
      when "tube"
        remedy.add_tube!(granules: change["granules"], tube_size: change["tube_size"], user: @user)
      when "finish"
        return remedy.finish!(user: @user) unless change["buy_again"]
        # As in finish!: cancelling the course would credit granules that are gone.
        raise Remedy::RunningCourse, remedy if remedy.active_prescriptions.any?

        # An empty tube is below any threshold, which keeps it on the shopping list.
        remedy.adjust_stock!(new_granules: 0, adjustment_type: :finished, user: @user)
      else
        remedy.adjust_stock!(new_granules: change["new_granules"], adjustment_type: change["adjustment_type"],
          user: @user, reason: change["reason"])
      end
    end

    # The family remedy the params name, or nil after telling the user why it
    # could not be picked. `missing_hint` is appended when it isn't in inventory.
    def find_remedy_or_reply(params, ask:, missing_hint: nil)
      name = normalize_query(params&.dig("remedy_name") || params&.dig("remedy"))
      unless name
        reply(t(ask))
        return
      end

      resolved = resolve_remedy_for(name, params["potency"], params["scale"])
      message = case resolved[:kind]
      when :found then return resolved[:remedy]
      when :ambiguous then resolved[:message]
      when :wrong_potency
        t("telegram.ai_router.lookup.wrong_variant", query: "#{name} #{params["potency"]}#{params["scale"]}", suggestion: resolved[:suggestion]).strip
      when :unknown_name
        [ t("telegram.ai_router.lookup.unknown_name", name: name), resolved[:suggestion] ].compact.join(" ")
      end
      message += "\n#{t(missing_hint)}" if missing_hint && resolved[:kind] != :ambiguous
      reply(message)
      nil
    end

    # Structured resolution result. Returns one of:
    #   { kind: :found, remedy: <Remedy> }
    #   { kind: :ambiguous, message: "Multiple matches...\n- ..." }
    #   { kind: :wrong_potency, suggestion: "Available Belladonna: 200K." }   (name matches but potency/scale filter excludes)
    #   { kind: :unknown_name, suggestion: "Did you mean Belladonna / Arnica Montana?" }  (no name match in family; suggestion may be nil if empty inventory)
    def resolve_remedy_for(name, potency = nil, scale = nil)
      base_scope = @family.remedies.named(name)
      filtered = base_scope.with_dilution(potency, scale)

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
        { kind: :ambiguous, message: t("telegram.ai_router.prescription.ambiguous", name: name, lines: lines.join("\n")) }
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
      t("telegram.ai_router.remedy.suggestion_did_you_mean", names: ranked.join(" / "))
    end

    def suggest_alternative_potencies(scope)
      variants = scope.map { |r| "#{r.potency}#{r.scale}" }.uniq
      sample_name = scope.first&.name
      return nil if variants.empty? || sample_name.blank?
      t("telegram.ai_router.remedy.suggestion_available", name: sample_name, variants: variants.join(", "))
    end

    # --- Security: rate limiting ---
    def rate_limited?
      key = "telegram_rate:#{@user.id}"
      count = Rails.cache.increment(key, 1, expires_in: 1.minute, initial: 0)
      # nil when the cache store can't count: a throttle must not break the chat.
      count.present? && count > RATE_LIMIT_PER_MINUTE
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
      conv = @user.telegram_conversations.active.where(flow: @flow).order(:id).last
      return conv if conv

      @user.telegram_conversations.create!(
        chat_id: @chat_id,
        flow: @flow,
        state: { "messages" => [] },
        expires_at: 30.minutes.from_now
      )
    end

    # The scan-correction conversation (created on photo upload) carries the
    # scan_session_id. Kept distinct from the ai_chat conversation so chat /
    # prescription / adjustment state never co-mingles with scan state. It
    # belongs to the Telegram chat: no other flow may confirm or edit its scan.
    # An album opens one per photo: what is typed is about the newest photo that
    # waits for review.
    def scan_conversation
      return unless @source == :telegram

      open = @user.telegram_conversations.active.where(flow: "scan_correction").order(id: :desc).to_a
      open.find { |conversation| scan_session_for(conversation)&.pending_review? } || open.first
    end

    def scan_session_for(conversation)
      session_id = conversation&.state_data&.dig("scan_session_id")
      @family.scan_sessions.find_by(id: session_id) if session_id
    end

    def add_user_message(conversation, content)
      text = content.is_a?(String) ? content : content.to_s
      messages = conversation.state_data["messages"] || []
      messages << { "role" => "user", "content" => text.first(MAX_MESSAGE_LENGTH) }
      messages = messages.last(MAX_HISTORY)
      conversation.update_state!("messages" => messages)
    end

    # --- I18n: per-user reply locale ---
    # Resolves to the linked User's saved locale when it's one of the app's
    # configured locales (config.i18n.available_locales, config/application.rb
    # -- kept in sync with the `locale` inclusion validation on User), else
    # falls back to config.i18n.default_locale. Mirrors ApplicationController#
    # to_available_locale's guard so a stray/legacy value on the user row can
    # never raise I18n::InvalidLocale.
    def resolve_locale(user)
      candidate = user.locale.to_s.downcase.to_sym
      I18n.available_locales.include?(candidate) ? candidate : I18n.default_locale
    end

    # Every user-facing AiRouter string goes through here so it's rendered in
    # the linked Telegram user's own language regardless of the ambient
    # I18n.locale (which ApplicationController#switch_locale sets from the
    # *web* session, if any, and is irrelevant to this Telegram user).
    # raise: true mirrors config.i18n.raise_on_missing_translations (which,
    # unlike ActionController's #t, plain I18n.t does not honour on its own).
    def t(key, **opts)
      I18n.t(key, locale: @locale, raise: true, **opts)
    end

    def granules(count)
      t("telegram.ai_router.granules", count: count)
    end

    def stock_of(remedy)
      t("telegram.ai_router.stock", remaining: remedy.remaining_granules, total: remedy.total_granules)
    end

    def confirm_cancel_keyboard(kind, id)
      TelegramNotifier.confirm_cancel_keyboard(
        confirm_text: t("telegram.ai_router.buttons.confirm"),
        cancel_text: t("telegram.ai_router.buttons.cancel"),
        confirm_data: "confirm_#{kind}:#{id}",
        cancel_data: "cancel_#{kind}:#{id}"
      )
    end

    def reply(text, reply_markup: nil)
      Rails.logger.info("AiRouter reply user=#{@user.id} action=#{@last_action || 'pre-dispatch'} bytes=#{text.to_s.bytesize}")
      # Every AiRouter reply is plain text (no intentional HTML tags), and it
      # interpolates DB-sourced names/brands that may contain < > & — escape the
      # whole message so HTML-mode parsing can't reject it. (Apostrophes are left
      # intact; Telegram does not support the numeric entity CGI.escapeHTML emits.)
      @notifier.send_message(chat_id: @chat_id, text: TelegramNotifier.escape_html(text), reply_markup: reply_markup)
      text
    end

    def fallback_reply(text)
      { "action" => "reply", "params" => { "text" => text } }
    end
  end
end
