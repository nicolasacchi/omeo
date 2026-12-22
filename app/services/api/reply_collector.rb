module Api
  # Stands in for TelegramNotifier behind Telegram::AiRouter and
  # Telegram::Callbacks: keeps their replies, as plain text, for the API answer.
  class ReplyCollector
    # What TelegramNotifier.escape_html produces.
    ENTITIES = { "&amp;" => "&", "&lt;" => "<", "&gt;" => ">" }.freeze

    attr_reader :replies

    def initialize
      @replies = []
    end

    def send_message(chat_id:, text:, reply_markup: nil)
      @replies << { text: plain_text(text), choices: choices(reply_markup) }
      true
    end

    private

    # Literal angle brackets arrive escaped, so tags must go before unescaping.
    def plain_text(html)
      html.gsub(/<[^>]*>/, "").gsub(/&(?:amp|lt|gt);/, ENTITIES)
    end

    def choices(reply_markup)
      buttons = reply_markup ? reply_markup[:inline_keyboard].flatten : []
      buttons.map { |button| { label: button[:text], choice: button[:callback_data] } }
    end
  end
end
