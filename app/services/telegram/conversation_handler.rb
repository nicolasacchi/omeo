module Telegram
  class ConversationHandler
    def initialize(user, chat_id, conversation)
      @user = user
      @chat_id = chat_id
      @conversation = conversation
      @state = conversation.state_data
    end

    def handle(text)
      return if @conversation.expired?
      @conversation.touch_expiry!

      case @conversation.flow
      when "scan_correction"
        handle_scan_correction(text)
      when "prescription"
        handle_prescription(text)
      end
    end

    def handle_callback(data)
      return if @conversation.expired?
      @conversation.touch_expiry!

      case @conversation.flow
      when "scan_correction"
        handle_scan_callback(data)
      when "prescription"
        handle_prescription_callback(data)
      end
    end

    private

    def handle_scan_correction(text)
      step = @state["step"]

      case step
      when "waiting"
        return
      when "review"
        if text&.strip&.downcase == "ok" || text&.strip&.downcase == "confirm"
          confirm_scan
        else
          parse_correction(text)
        end
      end
    end

    def handle_scan_callback(data)
      if data == "confirm_scan"
        confirm_scan
      end
    end

    def handle_prescription(text)
      step = @state["step"]

      case step
      when "select_remedy"
        select_remedy(text)
      when "confirm_remedy"
        confirm_remedy(text)
      when "select_member"
        select_member(text)
      when "set_granules"
        set_granules(text)
      when "set_doses"
        set_doses(text)
      when "set_days"
        set_days(text)
      when "confirm"
        confirm_prescription(text)
      end
    end

    def handle_prescription_callback(data)
      case data
      when "confirm_prescription"
        create_prescription
      when "cancel_prescription"
        reply("Prescription cancelled.")
        @conversation.destroy
      end
    end

    def select_remedy(text)
      remedies = @user.family.remedies.order(:name)

      match = if text.match?(/^\d+$/)
        remedies.offset(text.to_i - 1).first
      else
        q = ActiveRecord::Base.sanitize_sql_like(text.to_s.strip.first(50))
        remedies.where("name LIKE ? ESCAPE '\\'", "%#{q}%").first
      end

      if match
        @conversation.update_state!("remedy_id" => match.id, "step" => "select_member")
        reply("Found: <b>#{match.display_name}</b> (#{match.remaining_granules}/#{match.total_granules}g)\n\nFor whom? (type name or \"skip\")")
      else
        reply("Remedy not found. Try again with a number or name.")
      end
    end

    def confirm_remedy(text)
      if text&.strip&.downcase == "yes"
        @conversation.update_state!("step" => "select_member")
        reply("For whom? (type name or \"skip\")")
      else
        @conversation.update_state!("step" => "select_remedy", "remedy_id" => nil)
        reply("OK. Which remedy?")
      end
    end

    def select_member(text)
      if text&.strip&.downcase == "skip"
        @conversation.update_state!("family_member_id" => nil, "step" => "set_granules")
        reply("Granules per dose? (default: 3)")
      else
        q = ActiveRecord::Base.sanitize_sql_like(text.to_s.strip.first(50))
        member = @user.family.family_members.where("name LIKE ? ESCAPE '\\'", "%#{q}%").first
        @conversation.update_state!("family_member_id" => member&.id, "step" => "set_granules")
        reply("Granules per dose? (default: 3)")
      end
    end

    def set_granules(text)
      val = text.to_i > 0 ? text.to_i : 3
      @conversation.update_state!("granules_per_dose" => val, "step" => "set_doses")
      reply("Doses per day? (default: 3)")
    end

    def set_doses(text)
      val = text.to_i > 0 ? text.to_i : 3
      @conversation.update_state!("doses_per_day" => val, "step" => "set_days")
      reply("How many days? (default: 3)")
    end

    def set_days(text)
      val = text.to_i > 0 ? text.to_i : 3
      @conversation.update_state!("days" => val, "step" => "confirm")

      data = @conversation.state_data
      remedy = Remedy.find(data["remedy_id"])
      member = data["family_member_id"] ? FamilyMember.find(data["family_member_id"]) : nil
      g = data["granules_per_dose"]
      d = data["doses_per_day"]
      total = g * d * val
      remaining_after = remedy.remaining_granules - total

      summary = "📝 <b>Prescription Summary</b>\n\n"
      summary += "#{remedy.display_name}"
      summary += " for #{member.name}" if member
      summary += "\n#{g} granules × #{d}/day × #{val} days = #{total} granules"
      summary += "\nRemaining after: #{remaining_after}/#{remedy.total_granules}g"

      if remaining_after < 0
        summary += "\n\n⚠️ <b>Insufficient stock!</b> Only #{remedy.remaining_granules}g available."
        reply(summary)
        @conversation.destroy
        return
      end

      summary += "\n\nConfirm? (yes/no)"
      reply(summary)
    end

    def confirm_prescription(text)
      if text&.strip&.downcase == "yes"
        create_prescription
      else
        reply("Prescription cancelled.")
        @conversation.destroy
      end
    end

    def create_prescription
      data = @conversation.state_data
      remedy = @user.family.remedies.find(data["remedy_id"])

      prescription = @user.family.prescriptions.build(
        remedy: remedy,
        user: @user,
        family_member_id: data["family_member_id"],
        granules_per_dose: data["granules_per_dose"] || 3,
        doses_per_day: data["doses_per_day"] || 3,
        days: data["days"] || 3,
        reminders_enabled: false
      )
      prescription.save_and_deduct!
      LowStockChecker.new(remedy.reload).check!

      reply("✅ Prescription created!\n#{prescription.protocol_summary}\n#{remedy.display_name}: #{remedy.remaining_granules}g remaining")
      @conversation.destroy
    rescue Prescription::InsufficientStock
      reply("Insufficient stock — someone else may have just used some. Please try again.")
      @conversation.destroy
    rescue => e
      Rails.logger.error("ConversationHandler create_prescription failed: #{e.class} #{e.message}")
      reply("Could not create prescription right now. Please try again.")
      @conversation.destroy
    end

    def confirm_scan
      session = ScanSession.find(@state["scan_session_id"])
      merger = InventoryMerger.new(@user.family)
      merger.merge_scan_items(session.scan_items)
      session.confirmed!
      reply("✅ #{session.scan_items.count} remedies added to inventory.")
      @conversation.destroy
    end

    def parse_correction(text)
      session = ScanSession.find(@state["scan_session_id"])
      items = session.scan_items.order(:id)

      text.each_line do |line|
        match = line.strip.match(/^(\d+)\s+(.+)/)
        next unless match

        index = match[1].to_i - 1
        parts = match[2].split(/\s+/)
        item = items[index]
        next unless item

        item.update!(
          remedy_name: parts[0...-2].join(" "),
          potency: parts[-2],
          scale: parts[-1],
          corrected: true
        )
      end

      send_scan_results(session)
    end

    def send_scan_results(session)
      items = session.scan_items.order(:id).reload
      lines = items.each_with_index.map do |item, i|
        confidence = item.low_confidence? ? " ⚠️" : " ✅"
        brand = item.brand.present? ? " (#{item.brand})" : ""
        "#{i + 1}. #{item.remedy_name} #{item.potency}#{item.scale}#{brand} — #{item.estimated_granules}g#{confidence}"
      end

      @conversation.update_state!("step" => "review")
      reply("📋 Found #{items.count} remedies:\n\n#{lines.join("\n")}\n\nReply with corrections (e.g. \"3 Nux Vomica 200 K\") or \"OK\" to confirm.")
    end

    def reply(text)
      TelegramNotifier.send_message(chat_id: @chat_id, text: text)
    end
  end
end
