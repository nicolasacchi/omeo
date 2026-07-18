class TelegramWebhookController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :set_current_family

  MAX_BODY_BYTES = 1.megabyte
  SCAN_RATE_LIMIT_PER_MINUTE = 5
  LINK_RATE_LIMIT_PER_MINUTE = 10
  UNLINKED_RATE_LIMIT_PER_MINUTE = 10

  def receive
    unless verify_webhook_secret
      head :forbidden
      return
    end

    update = parse_update
    unless update.is_a?(Hash)
      head :bad_request
      return
    end

    if (message = update["message"]).is_a?(Hash)
      handle_message(message)
    elsif (callback = update["callback_query"]).is_a?(Hash)
      handle_callback(callback)
    end

    head :ok
  rescue => e
    Rails.logger.error("Telegram webhook error: #{e.class} #{e.message}\n#{e.backtrace.first(5).join("\n")}")
    head :ok
  end

  private

  def parse_update
    raw = request.raw_post.to_s
    return nil if raw.blank? || raw.bytesize > MAX_BODY_BYTES
    JSON.parse(raw)
  rescue JSON::ParserError => e
    Rails.logger.warn("Telegram webhook: malformed JSON (#{e.message})")
    nil
  end

  def handle_message(message)
    chat = message["chat"] || {}
    chat_id = chat["id"].to_s
    return if chat_id.blank?

    text = message["text"].is_a?(String) ? message["text"] : nil

    if text&.start_with?("/link")
      handle_link(chat_id, text)
      return
    end

    if text == "/start"
      # Shares a per-chat_id budget with the unlinked-reply branch below: drop
      # silently once over limit rather than replying, so a flood of /start
      # can't keep the outbound Bot API call amplification alive.
      return if rate_limited?("telegram_unlinked_rate:#{chat_id}", UNLINKED_RATE_LIMIT_PER_MINUTE)
      handle_start(chat_id)
      return
    end

    user = User.find_by(telegram_chat_id: chat_id)
    unless user
      # Same shared budget: an unlinked chat hammering the webhook gets no
      # reply once throttled (silent drop, not an error reply).
      return if rate_limited?("telegram_unlinked_rate:#{chat_id}", UNLINKED_RATE_LIMIT_PER_MINUTE)
      reply(chat_id, "Please link your account first.\nUse /link &lt;token&gt; with the token from your Remedium settings page.")
      return
    end

    Current.set(family: user.family) do
      if message["photo"].is_a?(Array) && message["photo"].any?
        handle_photo(user, chat_id, message["photo"])
        return
      end

      if text == "/help"
        handle_help(chat_id)
        return
      end

      Telegram::AiRouter.new(user, chat_id).process(text || "")
    end
  end

  # Callback data never routes through the LLM. Stale "yes" button presses
  # cannot hijack a later action via model classification.
  def handle_callback(callback)
    data = callback["data"].is_a?(String) ? callback["data"] : nil
    message = callback["message"] || {}
    chat_id = (message["chat"] || {})["id"].to_s
    callback_id = callback["id"].to_s
    return if chat_id.blank? || data.nil?

    user = User.find_by(telegram_chat_id: chat_id)
    return unless user

    Current.set(family: user.family) do
      dispatch_callback(user, chat_id, data)
    end
  ensure
    if callback_id.present?
      begin
        TelegramNotifier.api.answer_callback_query(callback_query_id: callback_id)
      rescue => e
        Rails.logger.warn("answer_callback_query failed: #{e.message}")
      end
    end
  end

  def dispatch_callback(user, chat_id, data)
    # Strict whitelist — only known action codes are accepted.
    case data
    when "confirm_scan", "confirm_prescription"
      Telegram::AiRouter.new(user, chat_id).process(data)
    when "cancel_scan", "cancel_prescription"
      reply(chat_id, "Cancelled.")
      user.telegram_conversations.each { |c| c.update_state!("pending_prescription" => nil, "pending_adjustment" => nil) }
    else
      Rails.logger.info("Unknown callback data: #{data.first(50).inspect}")
    end
  end

  def handle_start(chat_id)
    reply(chat_id, "Welcome to <b>Remedium</b>!\n\nI'm your homeopathy inventory assistant. You can talk to me in natural language!\n\nLink your account: /link &lt;token&gt;\n(Get your token from Settings in the web app)\n\nThen just tell me what you need — check stock, create prescriptions, or send a photo to scan tubes.")
  end

  def handle_link(chat_id, text)
    if rate_limited?("telegram_link_rate:#{chat_id}", LINK_RATE_LIMIT_PER_MINUTE)
      reply(chat_id, "Too many link attempts. Please wait a minute and try again.")
      return
    end

    token = text.split(" ", 2).last&.strip
    if token.blank? || token == "/link" || token.length > 64
      reply(chat_id, "Usage: /link &lt;token&gt;\nGet your token from Settings in the web app.")
      return
    end

    user = User.find_by(telegram_link_token: token)
    if user
      # Re-linking MOVES the chat to the new account: release it from any other
      # user first (atomically) so one chat_id never maps to two users/families.
      User.transaction do
        User.where(telegram_chat_id: chat_id).where.not(id: user.id).update_all(telegram_chat_id: nil)
        user.update!(telegram_chat_id: chat_id, telegram_link_token: nil)
      end
      reply(chat_id, "Account linked! You're connected as #{TelegramNotifier.escape_html(user.email)}.\n\nJust talk to me — ask about your inventory, create prescriptions, or send a photo to scan remedy tubes.")
    else
      reply(chat_id, "Invalid token. Please generate a new one from Settings.")
    end
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
    # Lost a race for this chat_id against a concurrent /link. Ask the user to retry.
    Rails.logger.warn("Telegram /link conflict for chat #{chat_id}: #{e.class} #{e.message}")
    reply(chat_id, "Couldn't link right now — please try again in a moment.")
  end

  def handle_photo(user, chat_id, photos)
    if rate_limited?("telegram_scan_rate:#{user.id}", SCAN_RATE_LIMIT_PER_MINUTE)
      reply(chat_id, "You're sending photos too quickly. Please wait a minute and try again.")
      return
    end

    last = photos.last.is_a?(Hash) ? photos.last : nil
    file_id = last && last["file_id"].is_a?(String) ? last["file_id"] : nil
    unless file_id
      reply(chat_id, "Could not read the uploaded photo. Please try again.")
      return
    end

    user.telegram_conversations.where(flow: "scan_correction").destroy_all

    scan_session = user.family.scan_sessions.create!(
      user: user,
      source: :telegram,
      status: :processing
    )

    conversation = user.telegram_conversations.create!(
      chat_id: chat_id,
      flow: "scan_correction",
      scan_session_id: scan_session.id,
      state: { "scan_session_id" => scan_session.id, "step" => "waiting", "messages" => [] },
      expires_at: 30.minutes.from_now
    )

    reply(chat_id, "Analyzing your photo... This takes a few minutes.")
    ProcessScanJob.perform_later(scan_session.id, telegram_file_id: file_id)
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.error("Photo scan session create failed: #{e.message}")
    reply(chat_id, "Could not start scan — please try again.")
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
    return false if secret.blank?
    ActiveSupport::SecurityUtils.secure_compare(secret, request.headers["X-Telegram-Bot-Api-Secret-Token"].to_s)
  end

  # Per-key sliding-window throttle (reuses the AiRouter#rate_limited? pattern).
  # Guards the expensive photo->ProcessScanJob path and /link attempts, which
  # otherwise bypass the AI router's 10/min limiter entirely.
  def rate_limited?(key, limit)
    count = Rails.cache.increment(key, 1, expires_in: 1.minute, initial: 0)
    # Fail open if the cache store can't count (e.g. null_store): a throttle
    # should never drop a legitimate request just because caching is disabled.
    count.present? && count > limit
  end
end
