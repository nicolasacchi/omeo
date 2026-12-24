module Telegram
  # How the wait for a photo sent to the bot ends: it is stored with its scan, or
  # given up. Both claim the scan by compare-and-swap, because it may have been
  # cancelled or given up in the meantime, and only the one that ended the wait
  # writes to the sender.
  class PhotoInbox
    class Unreadable < StandardError
      def initialize = super("not a photo the app can open")
    end

    def initialize(scan_session)
      @scan_session = scan_session
    end

    # Raises ScanPhoto::TooLarge or Unreadable, and then the scan is still waiting.
    def store(photo)
      check!(photo)
      # Uploaded before the claim: a scan must never be up for review without its photo.
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new(photo), filename: "telegram_photo.jpg")
      if claim(:pending_review) { @scan_session.image.attach(blob) }
        notify([ t(:saved, id: @scan_session.id), link ].compact.join("\n"))
      else
        blob.purge
      end
    end

    # reason: :failed or :too_large.
    def give_up(reason = :failed)
      notify(t(reason)) if claim(:failed)
    end

    private

    def check!(photo)
      raise Unreadable unless ScanSession::ACCEPTED_CONTENT_TYPES.include?(Marcel::MimeType.for(StringIO.new(photo)))

      ScanPhoto.check_size!(photo)
    rescue Vips::Error
      raise Unreadable
    end

    def claim(status)
      ScanSession.transaction do
        claimed = ScanSession.processing.where(id: @scan_session.id)
          .update_all(status: status, updated_at: Time.current) == 1
        yield if claimed && block_given?
        claimed
      end
    end

    # Nobody to tell once the sender unlinked the chat or deleted the account.
    def notify(text)
      chat_id = @scan_session.user&.telegram_chat_id
      TelegramNotifier.send_message(chat_id: chat_id, text: text) if chat_id
    end

    def link
      host = ENV["APP_DOMAIN"].presence
      Rails.application.routes.url_helpers.scan_session_url(@scan_session, host: host, protocol: "https") if host
    end

    def t(key, **args)
      I18n.t("telegram.photos.#{key}", locale: @scan_session.user&.locale, raise: true, **args)
    end
  end
end
