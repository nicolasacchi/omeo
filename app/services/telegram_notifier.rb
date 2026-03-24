class TelegramNotifier
  def self.bot
    @bot ||= Telegram::Bot::Client.new(ENV.fetch("TELEGRAM_BOT_TOKEN"))
  end

  def self.send_message(chat_id:, text:, reply_markup: nil)
    params = { chat_id: chat_id, text: text, parse_mode: "HTML" }
    params[:reply_markup] = reply_markup if reply_markup
    bot.api.send_message(params)
  rescue => e
    Rails.logger.error("Telegram send_message failed: #{e.message}")
  end

  def self.bot_token
    ENV.fetch("TELEGRAM_BOT_TOKEN", "")
  end
end
