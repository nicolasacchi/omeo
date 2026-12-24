# Brings a photo sent to the bot into the app, where a person or an agent reads it.
class FetchTelegramPhotoJob < ApplicationJob
  # Own queue and worker (config/queue.yml): the sender waits for the answer in
  # the chat, and a slow download must not hold up reminders.
  queue_as :scans

  retry_on Faraday::TimeoutError, Faraday::ConnectionFailed, Timeout::Error, Telegram::Bot::Exceptions::ResponseError,
    wait: :polynomially_longer, attempts: 3 do |job, error|
    job.give_up(error)
  end
  # The same photo stays too large or unreadable.
  discard_on(ScanPhoto::TooLarge) { |job, error| job.give_up(error, :too_large) }
  discard_on(Telegram::PhotoInbox::Unreadable) { |job, error| job.give_up(error) }

  def perform(scan_session_id, file_id)
    scan_session = ScanSession.processing.find_by(id: scan_session_id)
    Telegram::PhotoInbox.new(scan_session).store(download(file_id)) if scan_session
  end

  def give_up(error, reason = :failed)
    scan_session = ScanSession.find_by(id: arguments.first)
    return unless scan_session

    Rails.logger.error("FetchTelegramPhotoJob gave up on scan #{scan_session.id}: #{error.class} #{error.message}")
    Telegram::PhotoInbox.new(scan_session).give_up(reason)
  end

  private

  def download(file_id)
    file = TelegramNotifier.api.get_file(file_id: file_id)
    raise ScanPhoto::TooLarge if file.file_size.to_i > ScanSession::MAX_IMAGE_BYTES

    # Telegram may not know the size beforehand.
    photo = TelegramNotifier.api.download(file)
    raise ScanPhoto::TooLarge if photo.bytesize > ScanSession::MAX_IMAGE_BYTES
    photo
  end
end
