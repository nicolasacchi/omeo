class TelegramNotifier
  # Telegram rejects messages over 4096 characters; stay a little below.
  MAX_TEXT_LENGTH = 4000

  def self.api
    @api ||= Telegram::Bot::Api.new(bot_token)
  end

  # Returns true if Telegram accepted the message, false if the send failed.
  # Callers that need delivery confirmation (e.g. reminder retry) check this;
  # fire-and-forget callers can ignore it.
  #
  # Long texts go out as several messages, with the buttons on the last one.
  # Sending stops at the first failure: buttons must never show up under a
  # message whose earlier part is missing.
  #
  # reply_markup is a plain Hash (see .confirm_cancel_keyboard) -- the
  # telegram-bot-ruby gem only auto-JSON-encodes its own Dry::Struct
  # Types::Base objects (anything responding to :to_compact_hash) or Arrays,
  # so a raw Hash must be serialized here or it would otherwise be posted as
  # nested form fields, which the Bot API does not understand for this
  # parameter (it expects a single JSON-encoded string).
  def self.send_message(chat_id:, text:, reply_markup: nil)
    *leading, last = split_text(text)
    leading.each { |chunk| api.send_message({ chat_id: chat_id, text: chunk, parse_mode: "HTML" }) }

    params = { chat_id: chat_id, text: last, parse_mode: "HTML" }
    params[:reply_markup] = reply_markup.to_json if reply_markup
    api.send_message(params)
    true
  rescue => e
    Rails.logger.error("Telegram send_message failed: #{e.message}")
    false
  end

  # Takes the inline buttons off an already sent message.
  def self.remove_keyboard(chat_id:, message_id:)
    api.edit_message_reply_markup(chat_id: chat_id, message_id: message_id, reply_markup: { inline_keyboard: [] }.to_json)
  rescue => e
    Rails.logger.warn("Telegram edit_message_reply_markup failed: #{e.message}")
  end

  # Splits on line boundaries; a single over-long line is cut hard, but never
  # inside an HTML entity, which would make Telegram reject the chunk.
  def self.split_text(text)
    return [ text ] if text.length <= MAX_TEXT_LENGTH

    chunks = []
    rest = text
    while rest.length > MAX_TEXT_LENGTH
      if (newline = rest.rindex("\n", MAX_TEXT_LENGTH))
        chunks << rest[0...newline]
        rest = rest[(newline + 1)..]
      else
        cut = hard_cut_position(rest)
        chunks << rest[0...cut]
        rest = rest[cut..]
      end
    end
    chunks << rest
    chunks.reject(&:blank?)
  end
  private_class_method :split_text

  def self.hard_cut_position(line)
    ampersand = line.rindex("&", MAX_TEXT_LENGTH - 1)
    entity = ampersand && line[ampersand, 10][/\A&#?\w{1,8};/]
    entity && ampersand + entity.length > MAX_TEXT_LENGTH ? ampersand : MAX_TEXT_LENGTH
  end
  private_class_method :hard_cut_position

  # Builds a single-row two-button inline keyboard for Confirm/Cancel-style
  # prompts (pending prescription / adjustment summaries). callback_data values
  # must be in Telegram::AiRouter::CALLBACK_ACTIONS -- presses are handled by
  # Telegram::Callbacks without ever going through the LLM.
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
