module Telegram
  # Says which photo a message is about ("📷 Photo 2 of today") while its sender
  # has several scans open in the chat, as after an album.
  module PhotoLabel
    # nil when no other scan is open: there is nothing to confuse it with.
    def self.for(scan_session)
      user = scan_session.user
      return unless user && scan_session.telegram? && other_open?(user, scan_session)

      same_day = user.scan_sessions.telegram.where(created_at: scan_session.created_at.all_day)
      I18n.t("telegram.photo_label", locale: user.locale, raise: true, number: same_day.where(id: ..scan_session.id).count)
    end

    def self.other_open?(user, scan_session)
      user.telegram_conversations.active.where(flow: "scan_correction").where.not(scan_session_id: scan_session.id)
        .joins(:scan_session).merge(ScanSession.where(status: [ :processing, :pending_review ])).exists?
    end
    private_class_method :other_open?
  end
end
