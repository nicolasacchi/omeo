class ProcessScanJob < ApplicationJob
  queue_as :default

  def perform(scan_session_id)
    scan_session = ScanSession.find(scan_session_id)
    return unless scan_session.processing?

    image_data = scan_session.image.download
    base64_image = Base64.strict_encode64(image_data)

    adapter = Vision::Adapter.instance
    results = adapter.analyze(base64_image)

    if results.empty?
      scan_session.update!(status: :pending_review)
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
    Rails.logger.error("ProcessScanJob failed for session #{scan_session_id}: #{e.message}")
    scan_session&.update(status: :pending_review) if scan_session&.processing?
    raise
  end

  private

  def notify_telegram(scan_session)
    conversation = TelegramConversation.find_by(
      user: scan_session.user,
      flow: "scan_correction"
    )
    return unless conversation

    Current.family = scan_session.family
    handler = Telegram::ConversationHandler.new(scan_session.user, conversation.chat_id, conversation)
    handler.send(:send_scan_results, scan_session)
  end
end
