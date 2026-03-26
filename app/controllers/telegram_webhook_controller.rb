class TelegramWebhookController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :set_current_family

  def receive
    unless verify_webhook_secret
      head :forbidden
      return
    end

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

    # Account linking — no auth needed
    if message.text&.start_with?("/link")
      handle_link(chat_id, message.text)
      return
    end

    if message.text == "/start"
      handle_start(chat_id)
      return
    end

    unless user
      reply(chat_id, "Please link your account first.\nUse /link &lt;token&gt; with the token from your Remedium settings page.")
      return
    end

    Current.family = user.family

    # Photo uploads go to scan flow directly
    if message.photo && message.photo.any?
      handle_photo(user, chat_id, message)
      return
    end

    # Slash commands as shortcuts (still work for power users)
    if message.text == "/help"
      handle_help(chat_id)
      return
    end

    # Everything else goes through AI router
    Telegram::AiRouter.new(user, chat_id).process(message.text || "")
  end

  def handle_callback(callback)
    chat_id = callback.message.chat.id.to_s
    user = User.find_by(telegram_chat_id: chat_id)
    return unless user

    Current.family = user.family
    # Route callback data through AI as text
    Telegram::AiRouter.new(user, chat_id).process(callback.data)

    TelegramNotifier.api.answer_callback_query(callback_query_id: callback.id)
  rescue => e
    Rails.logger.error("Callback error: #{e.message}")
  end

  def handle_start(chat_id)
    reply(chat_id, "Welcome to <b>Remedium</b>!\n\nI'm your homeopathy inventory assistant. You can talk to me in natural language!\n\nLink your account: /link &lt;token&gt;\n(Get your token from Settings in the web app)\n\nThen just tell me what you need — check stock, create prescriptions, or send a photo to scan tubes.")
  end

  def handle_link(chat_id, text)
    token = text.split(" ", 2).last&.strip
    if token.blank? || token == "/link"
      reply(chat_id, "Usage: /link &lt;token&gt;\nGet your token from Settings in the web app.")
      return
    end

    user = User.find_by(telegram_link_token: token)
    if user
      user.update!(telegram_chat_id: chat_id, telegram_link_token: nil)
      reply(chat_id, "Account linked! You're connected as #{user.email}.\n\nJust talk to me — ask about your inventory, create prescriptions, or send a photo to scan remedy tubes.")
    else
      reply(chat_id, "Invalid token. Please generate a new one from Settings.")
    end
  end

  def handle_photo(user, chat_id, message)
    # Clean up old scan conversations
    user.telegram_conversations.where(flow: "scan_correction").destroy_all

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

    reply(chat_id, "Analyzing your photo... This takes a few minutes.")
    ProcessScanJob.perform_later(scan_session.id)

    user.telegram_conversations.create!(
      chat_id: chat_id,
      flow: "scan_correction",
      state: { "scan_session_id" => scan_session.id, "step" => "waiting", "messages" => [] },
      expires_at: 30.minutes.from_now
    )
  end

  def handle_help(chat_id)
    reply(chat_id, <<~HELP
      <b>Remedium — Inventory Assistant</b>

      Just talk to me naturally! Examples:
      - "show my inventory"
      - "how much belladonna do I have?"
      - "prescribe arnica for Marco, 3 granules twice a day for 5 days"
      - "what's running low?"
      - "show recent prescriptions"

      Or use shortcuts:
      /inventory /stock /history /members /help

      Send a <b>photo</b> to scan remedy tubes.
    HELP
    )
  end

  def reply(chat_id, text)
    TelegramNotifier.send_message(chat_id: chat_id, text: text)
  end

  def verify_webhook_secret
    secret = ENV["TELEGRAM_WEBHOOK_SECRET"]
    return true if secret.blank?
    ActiveSupport::SecurityUtils.secure_compare(secret, request.headers["X-Telegram-Bot-Api-Secret-Token"].to_s)
  end

  def webhook_secret
    ENV["TELEGRAM_WEBHOOK_SECRET"]
  end
end
