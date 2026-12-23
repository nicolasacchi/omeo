class ProcessScanJob < ApplicationJob
  # Own queue and worker (config/queue.yml): starts at once, never blocks reminders.
  queue_as :scans

  MAX_IMAGE_DIMENSION = 1024
  JPEG_QUALITY = 80
  MAX_DOWNLOAD_BYTES = 15.megabytes
  DOWNLOAD_TIMEOUT = 30
  DOWNLOAD_OPEN_TIMEOUT = 5
  # Telegram rejects messages above 4096 characters.
  MAX_TELEGRAM_TEXT = 3900

  # Errors worth retrying: a transient vision failure (now raised by the
  # adapters instead of swallowed) and the Telegram image download. The block
  # runs only once attempts are exhausted — that is where we mark the scan
  # failed and notify the user. Marking failed inside `perform` would defeat the
  # retry, because perform early-returns on `unless processing?`.
  retry_on Vision::TransientError, Faraday::TimeoutError, Faraday::ConnectionFailed, Timeout::Error,
    wait: :polynomially_longer, attempts: 3 do |job, error|
    session = ScanSession.find_by(id: job.arguments.first)
    next unless session&.processing?
    Rails.logger.error("ProcessScanJob giving up after retries for session #{session.id}: #{error.class} #{error.message}")
    session.update(status: :failed)
    job.notify_telegram_failed(session) if session.telegram?
  end
  discard_on ActiveJob::DeserializationError
  # A non-retryable vision API error (auth/4xx) is fully handled in perform's
  # terminal rescue (session marked failed + user notified + logged), so discard
  # the re-raised error instead of recording a redundant failed-job artifact.
  discard_on Vision::ApiError
  # Handled there too: the same photo stays too large.
  discard_on ScanPhoto::TooLarge

  def perform(scan_session_id, telegram_file_id: nil)
    scan_session = ScanSession.find(scan_session_id)
    return unless scan_session.processing?

    if telegram_file_id.present? && !scan_session.image.attached?
      attach_from_telegram(scan_session, telegram_file_id)
    end

    unless scan_session.image.attached?
      Rails.logger.error("ProcessScanJob: scan_session #{scan_session_id} has no image, marking failed")
      scan_session.update!(status: :failed)
      notify_telegram_failed(scan_session)
      return
    end

    image_data = preprocess_image(scan_session.image.download)
    base64_image = Base64.strict_encode64(image_data)

    Rails.logger.info("ProcessScanJob: calling Vision API (#{image_data.bytesize} bytes image, #{base64_image.length} chars base64)")

    results = call_vision_with_typing(scan_session, base64_image)

    Rails.logger.info("ProcessScanJob: Vision API returned #{results.length} results")
    if results.length > ScanSession::MAX_ITEMS
      Rails.logger.warn("ProcessScanJob: capping #{results.length} results at #{ScanSession::MAX_ITEMS}; #{results.length - ScanSession::MAX_ITEMS} dropped")
    end

    # Atomic swap: destroy any partial items from prior attempts, rebuild, flip
    # status — all inside a single transaction so retry can never leave the
    # session with a mix of stale and fresh items. The status flip is a CAS: a
    # scan cancelled during the vision call, or already finished by another run
    # and confirmed, must not reopen for review.
    saved = ScanSession.transaction do
      next false unless ScanSession.processing.where(id: scan_session.id)
        .update_all(status: ScanSession.statuses[:pending_review], updated_at: Time.current) == 1
      scan_session.scan_items.destroy_all
      results.first(ScanSession::MAX_ITEMS).each do |result|
        ScanItem.from_reading(result).update!(scan_session: scan_session)
      end
      true
    end
    unless saved
      Rails.logger.info("ProcessScanJob: session #{scan_session_id} is no longer processing, results discarded")
      return
    end
    scan_session.reload

    if results.empty?
      notify_telegram_empty(scan_session) if scan_session.telegram?
    else
      notify_telegram(scan_session) if scan_session.telegram?
    end
  rescue Vision::TransientError, Faraday::TimeoutError, Faraday::ConnectionFailed, Timeout::Error
    # Retryable: hand off to retry_on (which marks failed + notifies only once
    # attempts are exhausted). Do NOT demote to :failed here, or the retry's
    # `return unless processing?` guard would no-op every subsequent attempt.
    raise
  rescue => e
    Rails.logger.error("ProcessScanJob failed for session #{scan_session_id}: #{e.class} #{e.message}")
    # Only demote to :failed when the work had not already committed — a
    # post-commit notification error must not roll a finished scan back.
    if scan_session&.processing?
      scan_session.update(status: :failed)
      notify_telegram_failed(scan_session) if scan_session.telegram?
    end
    raise
  end

  # Tells the sender that a scan was marked failed, here or by the reaper.
  def notify_telegram_failed(scan_session)
    conversation = find_scan_conversation(scan_session)
    return unless conversation

    reason = if scan_session.photo_too_large? then "failed_too_large"
    elsif scan_session.retryable? then "failed_retryable"
    else "failed"
    end
    send_final_message(scan_session, conversation, reason)
  end

  private

  def attach_from_telegram(scan_session, file_id)
    file_info = TelegramNotifier.api.get_file(file_id: file_id)
    file_path = file_info.respond_to?(:file_path) ? file_info.file_path : file_info.dig("result", "file_path")
    raise "Telegram get_file returned no file_path" if file_path.blank?

    file_url = "https://api.telegram.org/file/bot#{TelegramNotifier.bot_token}/#{file_path}"
    image_data = download_limited(file_url)

    scan_session.image.attach(
      io: StringIO.new(image_data),
      filename: "telegram_scan.jpg",
      content_type: "image/jpeg"
    )
  end

  def download_limited(url)
    conn = Faraday.new do |f|
      f.options.timeout = DOWNLOAD_TIMEOUT
      f.options.open_timeout = DOWNLOAD_OPEN_TIMEOUT
    end
    response = conn.get(url)

    content_length = response.headers["content-length"].to_i
    if content_length > MAX_DOWNLOAD_BYTES
      raise "Telegram file too large (#{content_length} bytes)"
    end

    body = response.body.to_s
    if body.bytesize > MAX_DOWNLOAD_BYTES
      raise "Telegram file body exceeded #{MAX_DOWNLOAD_BYTES} bytes"
    end
    body
  end

  def call_vision_with_typing(scan_session, base64_image)
    chat_id = scan_session.telegram? ? find_scan_conversation(scan_session)&.chat_id : nil

    stop_typing = false
    typing_thread = if chat_id
      Thread.new do
        until stop_typing
          TelegramNotifier.send_chat_action(chat_id: chat_id, action: "typing")
          sleep 5
        end
      end
    end

    Vision::Adapter.instance.analyze(base64_image)
  ensure
    stop_typing = true
    typing_thread&.join(2)
  end

  # Shrink-on-load: thumbnail_buffer decodes only enough of the source to
  # produce the target size, instead of decoding the full image at native
  # resolution first (Vips::Image.new_from_buffer + thumbnail_image). Interlaced
  # PNG and progressive JPEG are decoded whole all the same, and a small file can
  # decode to gigabytes and OOM the shared Puma process: hence the size check on
  # the header first. `size: :down` refuses to upsize
  # small images. thumbnail_buffer honours EXIF orientation itself (the
  # `no_rotate` option defaults to false), so no separate #autorot call is
  # needed. Any failure here (corrupt/unsupported image) propagates to
  # perform's terminal rescue, which marks the scan failed and notifies the
  # user — we no longer silently fall back to shipping the undecoded original.
  def preprocess_image(raw_data)
    ScanPhoto.check_size!(raw_data)
    img = Vips::Image.thumbnail_buffer(raw_data, MAX_IMAGE_DIMENSION, height: MAX_IMAGE_DIMENSION, size: :down)
    img = img.sharpen(sigma: 1.0)
    img.jpegsave_buffer(Q: JPEG_QUALITY, strip: true)
  end

  def find_scan_conversation(scan_session)
    TelegramConversation.find_by(user: scan_session.user, flow: "scan_correction", scan_session_id: scan_session.id) ||
      TelegramConversation.where(user: scan_session.user, flow: "scan_correction")
        .find { |c| c.state_data["scan_session_id"] == scan_session.id }
  end

  def notify_telegram_empty(scan_session)
    conversation = find_scan_conversation(scan_session)
    send_final_message(scan_session, conversation, "empty") if conversation
  end

  # Nothing to review, so the conversation ends with it.
  def send_final_message(scan_session, conversation, key)
    text = [ Telegram::PhotoLabel.for(scan_session), telegram_text(scan_session, key) ].compact.join("\n")
    TelegramNotifier.send_message(chat_id: conversation.chat_id, text: text)
    conversation.destroy
  end

  def notify_telegram(scan_session)
    conversation = find_scan_conversation(scan_session)
    return unless conversation

    send_scan_results(scan_session, conversation)
  end

  # Sends the scan results to the Telegram chat and moves the conversation into
  # the "review" step (where AiRouter handles corrections / confirmation).
  # Dynamic OCR values are HTML-escaped for Telegram's HTML parse mode. The
  # numbers are positions in the whole scan: AiRouter's corrections use them.
  def send_scan_results(scan_session, conversation)
    unclear, clear = scan_session.numbered_items.partition { |item, _| item.unclear? }
    known_count = scan_session.known_items.size

    lines = [ Telegram::PhotoLabel.for(scan_session) ].compact
    if clear.any?
      lines << telegram_text(scan_session, "found", count: clear.size)
      lines << telegram_text(scan_session, "known", count: known_count) if known_count.positive?
      lines << ""
      clear.each { |item, number| lines << result_line(scan_session, item, number) }
      lines << ""
    end
    if unclear.any?
      lines << telegram_text(scan_session, "unclear", count: unclear.size) << ""
      unclear.each { |item, number| lines << unclear_line(scan_session, item, number) }
      lines << "" << telegram_text(scan_session, "unclear_instructions", number: unclear.first.last)
    end
    lines << telegram_text(scan_session, "instructions")

    conversation.update_state!("step" => "review")
    *leading, last = split_message(lines)
    leading.each { |text| TelegramNotifier.send_message(chat_id: conversation.chat_id, text: text) }
    TelegramNotifier.send_message(
      chat_id: conversation.chat_id,
      text: last,
      reply_markup: Telegram::Keyboards.scan_review(scan_session, locale: scan_session.user.locale)
    )
  end

  def result_line(scan_session, item, number)
    telegram_text(scan_session, "item",
      number: number,
      name: TelegramNotifier.escape_html(item.remedy_name),
      dilution: "#{item.potency}#{item.scale}",
      brand: item.brand.present? ? " (#{TelegramNotifier.escape_html(item.brand)})" : "",
      granules: item.estimated_granules,
      mark: item.low_confidence? ? "⚠️" : "✅")
  end

  def unclear_line(scan_session, item, number)
    telegram_text(scan_session, "unclear_item",
      number: number,
      name: TelegramNotifier.escape_html(item.remedy_name),
      dilution: [ item.potency, item.scale ].map { |part| part.presence || "?" }.join(" "),
      brand: item.brand.present? ? " (#{TelegramNotifier.escape_html(item.brand)})" : "",
      note: item.note.present? ? " — #{TelegramNotifier.escape_html(item.note)}" : "")
  end

  # Splits on line boundaries only, so an HTML entity is never cut in half.
  def split_message(lines)
    lines.each_with_object([]) do |line, messages|
      if messages.any? && messages.last.length + 1 + line.length <= MAX_TELEGRAM_TEXT
        messages.last << "\n" << line
      else
        messages << line.dup
      end
    end
  end

  def telegram_text(scan_session, key, **args)
    I18n.t("telegram.scan_results.#{key}", locale: scan_session.user.locale, raise: true, **args)
  end
end
