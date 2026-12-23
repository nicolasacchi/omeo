class TelegramWebhookController < ApplicationController
  skip_before_action :verify_authenticity_token
  skip_before_action :set_current_family

  MAX_BODY_BYTES = 1.megabyte
  # A whole album: Telegram sends its up to ten photos as single messages.
  SCAN_RATE_LIMIT_PER_MINUTE = 10
  LINK_RATE_LIMIT_PER_MINUTE = 10
  UNLINKED_RATE_LIMIT_PER_MINUTE = 10
  HINT_RATE_LIMIT_PER_MINUTE = 5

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

    if duplicate?(update["update_id"])
      Rails.logger.info("Telegram webhook: dropped duplicate update #{update["update_id"]}")
    elsif (message = update["message"]).is_a?(Hash)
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

  # Telegram re-sends an update when our answer is slow (an LLM reply can take
  # 25 s), often while the first copy is still running: claim the id up front.
  # Stores also return false when the write itself failed, so only an entry that
  # is really there marks a duplicate; dropping a genuine message is worse than
  # answering twice.
  def duplicate?(update_id)
    return false if update_id.nil?

    key = "telegram_update:#{update_id}"
    Rails.cache.write(key, 1, unless_exist: true, expires_in: 1.hour) == false && Rails.cache.exist?(key)
  rescue => e
    Rails.logger.warn("Telegram webhook: duplicate check failed (#{e.class} #{e.message})")
    false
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
      # reply once throttled (silent drop, not an error reply). No linked
      # user yet, so this can only render in the default locale.
      return if rate_limited?("telegram_unlinked_rate:#{chat_id}", UNLINKED_RATE_LIMIT_PER_MINUTE)
      reply(chat_id, t("telegram.webhook.please_link", locale: locale_for(nil)))
      return
    end

    Current.set(family: user.family) do
      if (image = image_in(message))
        handle_photo(user, chat_id, image)
        return
      end

      if text.blank?
        return if rate_limited?("telegram_hint_rate:#{user.id}", HINT_RATE_LIMIT_PER_MINUTE)
        reply(chat_id, t("telegram.delivery.unsupported_message", locale: locale_for(user)))
        return
      end

      if text == "/help"
        handle_help(user, chat_id)
        return
      end

      Telegram::AiRouter.new(user, chat_id).process(text)
    end
  end

  # The largest size of a photo, or an image sent as a file (uncompressed, so it
  # reads better). nil when the message carries no image we can scan.
  def image_in(message)
    photos = message["photo"]
    return photos.last if photos.is_a?(Array) && photos.any?

    document = message["document"]
    return unless document.is_a?(Hash) && document["mime_type"].to_s.start_with?("image/")
    document if document["file_size"].to_i <= ScanSession::MAX_IMAGE_BYTES
  end

  def handle_callback(callback)
    data = callback["data"].is_a?(String) ? callback["data"] : nil
    message = callback["message"] || {}
    chat_id = (message["chat"] || {})["id"].to_s
    callback_id = callback["id"].to_s
    return if chat_id.blank? || data.nil?

    user = User.find_by(telegram_chat_id: chat_id)
    return unless user

    callbacks = Telegram::Callbacks.new(user, chat_id)
    if Current.set(family: user.family) { callbacks.handle(data) }
      TelegramNotifier.replace_keyboard(chat_id: chat_id, message_id: message["message_id"], reply_markup: callbacks.keyboard)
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

  def handle_start(chat_id)
    # /start may arrive from an already-linked chat (e.g. re-sent by the
    # user) or a brand-new one -- look the user up, if any, purely for locale.
    user = User.find_by(telegram_chat_id: chat_id)
    reply(chat_id, t("telegram.webhook.start", locale: locale_for(user)))
  end

  def handle_link(chat_id, text)
    if rate_limited?("telegram_link_rate:#{chat_id}", LINK_RATE_LIMIT_PER_MINUTE)
      reply(chat_id, t("telegram.webhook.link_rate_limited", locale: locale_for(nil)))
      return
    end

    token = text.split(" ", 2).last&.strip
    if token.blank? || token == "/link" || token.length > 64
      reply(chat_id, t("telegram.webhook.link_usage", locale: locale_for(nil)))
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
      reply(chat_id, t("telegram.webhook.link_success", locale: locale_for(user), email: TelegramNotifier.escape_html(user.email)))
    else
      reply(chat_id, t("telegram.webhook.link_invalid", locale: locale_for(nil)))
    end
  rescue ActiveRecord::RecordNotUnique, ActiveRecord::RecordInvalid => e
    # Lost a race for this chat_id against a concurrent /link. Ask the user to retry.
    Rails.logger.warn("Telegram /link conflict for chat #{chat_id}: #{e.class} #{e.message}")
    reply(chat_id, t("telegram.webhook.link_conflict", locale: locale_for(user)))
  end

  def handle_photo(user, chat_id, image)
    if rate_limited?("telegram_scan_rate:#{user.id}", SCAN_RATE_LIMIT_PER_MINUTE)
      reply(chat_id, t("telegram.webhook.photo_rate_limited", locale: locale_for(user)))
      return
    end

    file_id = image["file_id"] if image.is_a?(Hash)
    unless file_id.is_a?(String)
      reply(chat_id, t("telegram.webhook.photo_unreadable", locale: locale_for(user)))
      return
    end

    # Typed corrections are for the new photo. Scans whose results did not go out
    # yet keep theirs, as the other photos of an album do: ProcessScanJob answers
    # through it.
    user.telegram_conversations.where(flow: "scan_correction")
      .select { |conversation| conversation.state_data["step"] == "review" }.each(&:destroy)

    scan_session = user.family.scan_sessions.create!(
      user: user,
      source: :telegram,
      status: :processing
    )

    user.telegram_conversations.create!(
      chat_id: chat_id,
      flow: "scan_correction",
      scan_session_id: scan_session.id,
      state: { "scan_session_id" => scan_session.id, "step" => "waiting", "messages" => [] },
      expires_at: 30.minutes.from_now
    )

    reply(chat_id, t("telegram.webhook.photo_analyzing", locale: locale_for(user)))
    ProcessScanJob.perform_later(scan_session.id, telegram_file_id: file_id)
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.error("Photo scan session create failed: #{e.message}")
    reply(chat_id, t("telegram.webhook.photo_start_failed", locale: locale_for(user)))
  end

  def handle_help(user, chat_id)
    reply(chat_id, t("telegram.webhook.help", locale: locale_for(user)))
  end

  def reply(chat_id, text)
    TelegramNotifier.send_message(chat_id: chat_id, text: text)
  end

  # Resolves the reply locale for a (possibly nil/unlinked) Telegram user.
  # Mirrors ApplicationController#to_available_locale's guard so a stray value
  # on the user row can never raise I18n::InvalidLocale; nil (no linked user
  # yet -- /start, /link, unlinked-chat replies) falls back to the app default.
  def locale_for(user)
    candidate = user&.locale.to_s.downcase.to_sym
    I18n.available_locales.include?(candidate) ? candidate : I18n.default_locale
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
