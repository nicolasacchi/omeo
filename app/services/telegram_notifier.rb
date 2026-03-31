class TelegramNotifier
  def self.api
    @api ||= Telegram::Bot::Api.new(bot_token)
  end

  def self.send_message(chat_id:, text:, reply_markup: nil)
    params = { chat_id: chat_id, text: text, parse_mode: "HTML" }
    params[:reply_markup] = reply_markup if reply_markup
    api.send_message(params)
  rescue => e
    Rails.logger.error("Telegram send_message failed: #{e.message}")
  end

  def self.send_chat_action(chat_id:, action: "typing")
    api.send_chat_action(chat_id: chat_id, action: action)
  rescue => e
    Rails.logger.debug("Telegram send_chat_action failed: #{e.message}")
  end

  def self.bot_token
    ENV.fetch("TELEGRAM_BOT_TOKEN", "")
  end
end
