class TelegramWebhookController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :set_current_family

  def receive
    update = Telegram::Bot::Types::Update.new(params.permit!.to_h)

    if update.message
      handle_message(update.message)
    elsif update.callback_query
      handle_callback(update.callback_query)
    end

    head :ok
  rescue => e
    Rails.logger.error("Telegram webhook error: #{e.message}\n#{e.backtrace.first(5).join("\n")}")
    head :ok
  end

  private

  def handle_message(message)
    chat_id = message.chat.id.to_s
    user = User.find_by(telegram_chat_id: chat_id)

    if message.text&.start_with?("/link")
      handle_link(chat_id, message.text)
      return
    end

    if message.text == "/start"
      handle_start(chat_id)
      return
    end

    unless user
      reply(chat_id, "Please link your account first.\nUse /link <token> with the token from your Remedium settings page.")
      return
    end

    Current.family = user.family

    if message.photo && message.photo.any?
      handle_photo(user, chat_id, message)
      return
    end

    conversation = user.telegram_conversations.active.last

    if conversation
      Telegram::ConversationHandler.new(user, chat_id, conversation).handle(message.text)
      return
    end

    case message.text
    when "/inventory"
      handle_inventory(user, chat_id)
    when "/prescribe"
      handle_prescribe_start(user, chat_id)
    when "/history"
      handle_history(user, chat_id)
    when "/stock"
      handle_stock(user, chat_id)
    when "/members"
      handle_members(user, chat_id)
    when "/help"
      handle_help(chat_id)
    else
      handle_help(chat_id)
    end
  end

  def handle_callback(callback)
    chat_id = callback.message.chat.id.to_s
    user = User.find_by(telegram_chat_id: chat_id)
    return unless user

    Current.family = user.family
    conversation = user.telegram_conversations.active.last

    if conversation
      Telegram::ConversationHandler.new(user, chat_id, conversation).handle_callback(callback.data)
    end

    TelegramNotifier.api.answer_callback_query(callback_query_id: callback.id)
  rescue => e
    Rails.logger.error("Callback error: #{e.message}")
  end

  def handle_start(chat_id)
    reply(chat_id, "Welcome to <b>Remedium</b>!\n\nLink your account with /link &lt;token&gt;\nGet your token from the Settings page in the web app.\n\nType /help for available commands.")
  end

  def handle_link(chat_id, text)
    token = text.split(" ", 2).last&.strip
    if token.blank? || token == "/link"
      reply(chat_id, "Usage: /link <token>\nGet your token from Settings in the web app.")
      return
    end

    user = User.find_by(telegram_link_token: token)
    if user
      user.update!(telegram_chat_id: chat_id, telegram_link_token: nil)
      reply(chat_id, "Account linked! You're connected as #{user.email}.\nType /help for commands.")
    else
      reply(chat_id, "Invalid token. Please generate a new one from Settings.")
    end
  end

  def handle_inventory(user, chat_id)
    remedies = user.family.remedies.order(:name)
    if remedies.empty?
      reply(chat_id, "No remedies in inventory. Scan some tubes to get started!")
      return
    end

    lines = remedies.map do |r|
      pct = r.fill_percentage.to_i
      bar = fill_bar(pct)
      status = r.low_stock? ? " ⚠️" : ""
      "#{r.name} #{r.potency}#{r.scale}\n#{bar} #{r.remaining_granules}/#{r.total_granules}g (#{pct}%)#{status}"
    end

    reply(chat_id, "📦 <b>Inventory</b>\n\n#{lines.join("\n\n")}")
  end

  def handle_photo(user, chat_id, message)
    photo = message.photo.last
    file_info = TelegramNotifier.api.get_file(file_id: photo.file_id)
    file_path = file_info.respond_to?(:file_path) ? file_info.file_path : file_info.dig("result", "file_path")
    file_url = "https://api.telegram.org/file/bot#{TelegramNotifier.bot_token}/#{file_path}"

    image_data = Faraday.get(file_url).body
    scan_session = user.family.scan_sessions.create!(
      user: user,
      source: :telegram,
      status: :processing
    )
    scan_session.image.attach(io: StringIO.new(image_data), filename: "telegram_scan.jpg", content_type: "image/jpeg")

    reply(chat_id, "📷 Processing your scan...")
    ProcessScanJob.perform_later(scan_session.id)

    conversation = user.telegram_conversations.create!(
      chat_id: chat_id,
      flow: "scan_correction",
      state: { scan_session_id: scan_session.id, step: "waiting" },
      expires_at: 10.minutes.from_now
    )
  end

  def handle_prescribe_start(user, chat_id)
    user.telegram_conversations.active.destroy_all

    conversation = user.telegram_conversations.create!(
      chat_id: chat_id,
      flow: "prescription",
      state: { step: "select_remedy" },
      expires_at: 10.minutes.from_now
    )

    remedies = user.family.remedies.order(:name).limit(20)
    if remedies.empty?
      reply(chat_id, "No remedies in inventory. Scan some first!")
      conversation.destroy
      return
    end

    list = remedies.each_with_index.map { |r, i| "#{i + 1}. #{r.display_name} (#{r.remaining_granules}g)" }
    reply(chat_id, "Which remedy? Type the number or part of the name.\n\n#{list.join("\n")}")
  end

  def handle_history(user, chat_id)
    prescriptions = user.family.prescriptions.includes(:remedy, :family_member).order(created_at: :desc).limit(10)
    if prescriptions.empty?
      reply(chat_id, "No prescriptions yet.")
      return
    end

    lines = prescriptions.map do |rx|
      person = rx.family_member&.name || "—"
      "#{rx.created_at.strftime('%b %d')} | #{rx.remedy.display_name} for #{person}\n#{rx.protocol_summary} [#{rx.status}]"
    end

    reply(chat_id, "📝 <b>Recent Prescriptions</b>\n\n#{lines.join("\n\n")}")
  end

  def handle_stock(user, chat_id)
    low = user.family.remedies.low_stock(user.family.low_stock_threshold_percent)
    if low.empty?
      reply(chat_id, "All remedies are well stocked!")
      return
    end

    lines = low.map { |r| "⚠️ #{r.display_name} — #{r.remaining_granules}g (#{r.fill_percentage.to_i}%)" }
    reply(chat_id, "🔴 <b>Low Stock</b>\n\n#{lines.join("\n")}")
  end

  def handle_members(user, chat_id)
    members = user.family.family_members.order(:name)
    if members.empty?
      reply(chat_id, "No family members. Add them from the web app Settings page.")
      return
    end

    reply(chat_id, "👨‍👩‍👧‍👦 <b>Family Members</b>\n\n#{members.map(&:name).join("\n")}")
  end

  def handle_help(chat_id)
    reply(chat_id, <<~HELP
      <b>Remedium Bot Commands</b>

      📷 Send a <b>photo</b> — Scan remedy tubes
      /inventory — View all remedies
      /prescribe — Create a prescription
      /history — Recent prescriptions
      /stock — Low stock items
      /members — Family members
      /link &lt;token&gt; — Link Telegram account
      /help — This message
    HELP
    )
  end

  def reply(chat_id, text)
    TelegramNotifier.send_message(chat_id: chat_id, text: text)
  end

  def fill_bar(percent)
    filled = (percent / 10.0).round
    "█" * filled + "░" * (10 - filled)
  end
end
