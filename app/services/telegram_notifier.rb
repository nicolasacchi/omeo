class TelegramNotifier
  def self.api
    @api ||= Telegram::Bot::Api.new(bot_token)
  end

  # Returns true if Telegram accepted the message, false if the send failed.
  # Callers that need delivery confirmation (e.g. reminder retry) check this;
  # fire-and-forget callers can ignore it.
  #
  # reply_markup is a plain Hash (see .confirm_cancel_keyboard) -- the
  # telegram-bot-ruby gem only auto-JSON-encodes its own Dry::Struct
  # Types::Base objects (anything responding to :to_compact_hash) or Arrays,
  # so a raw Hash must be serialized here or it would otherwise be posted as
  # nested form fields, which the Bot API does not understand for this
  # parameter (it expects a single JSON-encoded string).
  def self.send_message(chat_id:, text:, reply_markup: nil)
    params = { chat_id: chat_id, text: text, parse_mode: "HTML" }
    params[:reply_markup] = reply_markup.to_json if reply_markup
    api.send_message(params)
    true
  rescue => e
    Rails.logger.error("Telegram send_message failed: #{e.message}")
    false
  end

  # Builds a single-row two-button inline keyboard for Confirm/Cancel-style
  # prompts (pending prescription / adjustment / scan summaries). callback_data
  # values must match TelegramWebhookController#dispatch_callback's whitelist
  # (see Telegram::AiRouter::CALLBACK_ACTIONS) -- callback presses are dispatched
  # server-side without ever going through the LLM.
  def self.confirm_cancel_keyboard(confirm_text:, cancel_text:, confirm_data:, cancel_data:)
    {
      inline_keyboard: [
        [
          { text: confirm_text, callback_data: confirm_data },
          { text: cancel_text, callback_data: cancel_data }
        ]
      ]
    }
  end

  def self.send_chat_action(chat_id:, action: "typing")
    api.send_chat_action(chat_id: chat_id, action: action)
  rescue => e
    Rails.logger.debug("Telegram send_chat_action failed: #{e.message}")
  end

  # Escape the only three characters Telegram's HTML parse mode treats as markup.
  # Deliberately NOT CGI.escapeHTML, which also escapes ' -> &#39; — a numeric
  # entity Telegram does not support and would render literally. Use this to wrap
  # dynamic values (OCR remedy names, brands, member names) before interpolating
  # them into an HTML-mode message, so a stray < > & cannot break tag balance and
  # make Telegram reject the whole send.
  def self.escape_html(text)
    text.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
  end

  def self.bot_token
    ENV.fetch("TELEGRAM_BOT_TOKEN", "")
  end
end
