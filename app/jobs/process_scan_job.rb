class ProcessScanJob < ApplicationJob
  queue_as :default

  MAX_IMAGE_DIMENSION = 1024
  JPEG_QUALITY = 80

  def perform(scan_session_id)
    scan_session = ScanSession.find(scan_session_id)
    return unless scan_session.processing?

    image_data = preprocess_image(scan_session.image.download)
    base64_image = Base64.strict_encode64(image_data)

    Rails.logger.info("ProcessScanJob: calling Vision API (#{image_data.bytesize} bytes image, #{base64_image.length} chars base64)")

    adapter = Vision::Adapter.instance
    results = adapter.analyze(base64_image)

    Rails.logger.info("ProcessScanJob: Vision API returned #{results.length} results")

    if results.empty?
      scan_session.update!(status: :pending_review)
      notify_telegram_empty(scan_session) if scan_session.telegram?
      return
    end

    results.each do |result|
      item = scan_session.scan_items.build(
        remedy_name: RemedyNormalizer.normalize(result[:remedy_name]) || result[:remedy_name],
        potency: result[:potency],
        scale: result[:scale],
        brand: result[:brand],
        confidence: result[:confidence]
      )
      item.auto_fill_granules!
      item.save!
    end

    scan_session.pending_review!
    notify_telegram(scan_session) if scan_session.telegram?
  rescue => e
    Rails.logger.error("ProcessScanJob failed for session #{scan_session_id}: #{e.class} #{e.message}")
    scan_session&.update(status: :pending_review) if scan_session&.processing?
    raise
  end

  private

  def preprocess_image(raw_data)
    img = Vips::Image.new_from_buffer(raw_data, "")
    img = img.autorot
    img = img.thumbnail_image(MAX_IMAGE_DIMENSION, height: MAX_IMAGE_DIMENSION)
    img = img.sharpen(sigma: 1.0)
    img.jpegsave_buffer(Q: JPEG_QUALITY, strip: true)
  rescue => e
    Rails.logger.warn("Image preprocessing failed (#{e.message}), using original")
    raw_data
  end

  def find_scan_conversation(scan_session)
    TelegramConversation.where(user: scan_session.user, flow: "scan_correction")
      .select { |c| c.state_data["scan_session_id"] == scan_session.id }
      .first
  end

  def notify_telegram_empty(scan_session)
    conversation = find_scan_conversation(scan_session)
    return unless conversation
    TelegramNotifier.send_message(
      chat_id: conversation.chat_id,
      text: "Could not detect remedies in this image. The Vision API may be slow — try again or upload a clearer photo."
    )
    conversation.destroy
  end

  def notify_telegram(scan_session)
    conversation = find_scan_conversation(scan_session)
    return unless conversation

    Current.family = scan_session.family
    handler = Telegram::ConversationHandler.new(scan_session.user, conversation.chat_id, conversation)
    handler.send(:send_scan_results, scan_session)
  end
end
